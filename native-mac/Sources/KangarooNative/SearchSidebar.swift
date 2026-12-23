import AppKit
import KangarooCore

final class SearchScopeButton: BorderlessButton {
  weak var search: SearchSidebar?
  override var acceptsFirstResponder: Bool { isEnabled }
  override func keyDown(with event: NSEvent) {
    guard event.keyCode == 48, let search,
      event.modifierFlags.intersection([.control, .option, .command]).isEmpty
    else { super.keyDown(with: event); return }
    if event.modifierFlags.contains(.shift) { window?.makeFirstResponder(search.input) }
    else { window?.makeFirstResponder(search.owner?.editorInputTarget) }
  }
}

private final class SearchResultRow: NSTableRowView {
  override func drawSelection(in dirtyRect: NSRect) {
    let rect = bounds.insetBy(dx: 1, dy: 1)
    let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
    NativeTheme.color("native-row-active").setFill()
    path.fill()
    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    NativeTheme.color("accent-strong").setFill()
    NSRect(x: rect.minX, y: rect.minY, width: 3, height: rect.height).fill()
    NSGraphicsContext.restoreGraphicsState()
  }
}

private final class SearchPageView: NSView {
  weak var sidebar: SearchSidebar?
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // Collapsing the sidebar and opening the calendar both detach the
    // workspace pane without changing the selected page's isHidden flag.
    if window == nil { sidebar?.suspendSearch() }
    else { sidebar?.resumeSearch() }
  }
}

final class SearchSidebar: NSViewController, NSSearchFieldDelegate, NSTableViewDataSource,
  NSTableViewDelegate
{
  struct Result {
    let url: URL
    let displayName: String
    let documentHash: String?
    let revision: UInt64?
    let entry: DocumentSearch.Entry
    let markdownHash: String?
    let tabID: String?
  }
  weak var owner: NativeApp?
  weak var displayedSession: Session?
  let input = NSSearchField(), scope = SearchScopeButton(), summary = NSTextField(labelWithString: ""),
    table = NSTableView(), indexButton = NSButton()
  var workspaceScope = true
  var results: [Result] = []
  var request: SearchRequest?
  var timer: Timer?
  var searching = false
  var pendingActivation = false
  deinit {
    request?.cancel()
    watchSetup?.cancel()
    timer?.invalidate()
  }
  fileprivate var workspaceWorker = WorkspaceSearchWorker()
  fileprivate var documentWorker = WorkspaceSearchWorker(megabytes: 8)
  private var indexedRoot: URL?
  func workspaceChanged() {
    suspendSearch()
    workspaceWorker = WorkspaceSearchWorker()
    documentWorker = WorkspaceSearchWorker(megabytes: 8)
    indexedRoot = nil
  }
  private var visible: Bool {
    guard isViewLoaded, !view.isHidden, let window = view.window else { return false }
    return window.isVisible && !window.isMiniaturized && !NSApp.isHidden && owner?.rendererClosed == false
  }
  @objc private func visibilityChanged(_ note: Notification) {
    if let window = note.object as? NSWindow, window !== view.window { return }
    switch note.name {
    case NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification, NSApplication.didHideNotification:
      suspendSearch()
    default: resumeSearch()
    }
  }
  func resumeSearch() {
    guard visible, request == nil, timer == nil else { return }
    schedule(immediate: true)
  }
  func suspendSearch() {
    stopWatching()
    cancelSearch()
    clearResults()
    searching = false
  }
  private func cancelSearch() {
    timer?.invalidate()
    timer = nil
    request?.cancel()
    request = nil
    workspaceWorker.clearPending()
    documentWorker.clearPending()
  }
  func clearResults() {
    pendingActivation = false
    results = []
    table.reloadData()
    summary.stringValue = ""
    summary.toolTip = nil
  }
  private var watch: WorkspaceWatch?
  private var watchedRoot: URL?
  private var watchSetup: SearchRequest?
  func stopWatching() {
    watchSetup?.cancel()
    watchSetup = nil
    watch?.stop()
    watchedRoot = nil
    watch = nil
  }
  private func prepareWatch(_ root: URL?) -> (() -> Void)? {
    if root != watchedRoot { stopWatching() }
    guard let root, watch == nil else { return nil }
    // A new query may replace the one that was about to install this watch.
    // Only the latest setup may publish callbacks to the main queue.
    watchSetup?.cancel()
    let setup = SearchRequest()
    watchSetup = setup
    watchedRoot = root
    return { [weak self] in
      guard !setup.cancelled else { return }
      // realpath and stream startup may block on a disconnected volume.
      let monitor = WorkspaceWatch(root: root, isRelevant: { path in
        let parts = path.split(separator: "/")
        guard !parts.contains(Substring(WorkspaceFiles.trash)), !parts.contains(where: { $0.hasPrefix(".") })
        else { return false }
        if !parts.contains("attachments") { return true }
        return !parts.dropLast().contains { $0.hasSuffix(".kangaroo") || $0.hasSuffix(".textbundle") }
      }) { [weak self] in
        guard !setup.cancelled else { return }
        self?.schedule()
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, !setup.cancelled, self.visible else { monitor.stop(); return }
        self.watch = monitor
      }
    }
  }
  override func loadView() {
    let page = SearchPageView()
    page.sidebar = self
    view = page
    for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification,
      NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification,
      NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged(_:)), name: name, object: nil)
    }
    input.placeholderString = NativeLanguage.text("搜索标题、正文、待办、附件")
    input.delegate = self
    input.sendsSearchStringImmediately = true
    input.target = self
    input.action = #selector(queryChanged)
    scope.search = self
    scope.target = self
    scope.action = #selector(toggleScope)
    scope.isBordered = false
    let row = NSStackView(views: [input, scope])
    row.spacing = 4
    summary.font = .systemFont(ofSize: 11)
    summary.textColor = .secondaryLabelColor
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result"))
    table.addTableColumn(column)
    table.headerView = nil
    table.rowHeight = 62
    summary.lineBreakMode = .byTruncatingTail
    summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    table.style = .plain
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(activateResult)
    table.backgroundColor = .clear
    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    configureIndexButton()
    let stack = NSStackView(views: [row, summary, scroll, indexButton])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
      stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
      stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
      indexButton.widthAnchor.constraint(equalTo: stack.widthAnchor),
      row.widthAnchor.constraint(equalTo: stack.widthAnchor),
      summary.widthAnchor.constraint(equalTo: stack.widthAnchor),
      scope.widthAnchor.constraint(equalToConstant: 25),
      scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
      scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
    ])
    updateScope()
  }
  func updateScope() {
    let workspace = workspaceScope && owner?.workspace != nil
    scope.image = NSImage(
      systemSymbolName: workspace ? "folder" : "doc.text",
      accessibilityDescription: NativeLanguage.text(workspace ? "工作空间搜索" : "当前文档搜索"))
    scope.toolTip = NativeLanguage.text(workspace ? "工作空间搜索 · 点击切换为当前文档" : "当前文档搜索 · 点击切换为工作空间")
    scope.setAccessibilityLabel(scope.toolTip)
    scope.isEnabled = owner?.workspace != nil
  }
  @objc func toggleScope() {
    pendingActivation = false
    workspaceScope.toggle()
    updateScope()
    schedule(immediate: true)
  }
  @objc func queryChanged() {
    pendingActivation = false
    results = []
    table.reloadData()
    schedule()
  }
  func documentChanged() {
    guard isViewLoaded else { return }
    if displayedSession !== owner?.current {
      pendingActivation = false
      results = []
      table.reloadData()
      displayedSession = owner?.current
      input.stringValue = owner?.current?.searchQuery ?? ""
    }
    schedule()
  }
  func schedule(immediate: Bool = false) {
    owner?.documentFind.documentChanged()
    cancelSearch()
    guard visible else { return }
    if composing {
      pendingActivation = false
      searching = false
      return
    }
    owner?.current?.searchQuery = input.stringValue
    if immediate {
      search()
    } else {
      timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
        self?.timer = nil
        self?.search()
      }
    }
  }
  private var composing: Bool { (input.currentEditor() as? NSTextView)?.hasMarkedText() == true }
  func search() {
    guard let owner, visible else { return }
    if composing { pendingActivation = false; searching = false; return }
    updateScope()
    let query = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    request?.cancel()
    let token = SearchRequest()
    request = token
    results = []
    table.reloadData()
    summary.toolTip = nil
    let searchable = !SearchEngine.normalize(query).isEmpty
    let startWatch = prepareWatch(!searchable || !workspaceScope ? nil : owner.workspace)
    guard searchable else {
      pendingActivation = false
      searching = false
      summary.stringValue = query.isEmpty ? NativeLanguage.text("输入关键词开始搜索")
        : (NativeLanguage.current == "en" ? "No matches found" : "没有找到匹配结果")
      return
    }
    let root = workspaceScope ? owner.workspace : nil
    let privateDrafts = owner.draftRecoveryRoot?.standardizedFileURL
    let cache = root == nil ? nil : WorkspaceSearchSettings.shared.store
    let legacyCacheDirectory = owner.legacyDatabaseCacheDirectory
    let sessions = owner.sessions.filter { session in
      if session === owner.current { return true }
      guard let root else { return false }
      // Drafts have a temporary backing directory outside the workspace.
      return session.isUntitled || WorkspaceFiles.contains(session.store.url, in: root)
    }
    let snapshots = sessions.map { ($0.store.url, $0.document, $0.store.manifest, $0.tabID,
      $0.title, $0.isUntitled, $0.searchRevision) }
    if root == nil && snapshots.isEmpty {
      pendingActivation = false
      searching = false
      summary.stringValue = NativeLanguage.text("请先打开文档")
      return
    }
    searching = true
    summary.stringValue = NativeLanguage.text("正在搜索…")
    if let root, indexedRoot != root {
      workspaceWorker = WorkspaceSearchWorker()
      indexedRoot = root
    }
    let worker = root == nil ? documentWorker : workspaceWorker
    worker.submit { [weak self] index in
      startWatch?()
      guard !token.cancelled else { return }
      index.beginScan()
      var found = DocumentSearch.Results<Result>(query: query)
      var status = WorkspaceSearchIndex.Scan()
      var seen = Set<String>()
      let trash = root?.appendingPathComponent(WorkspaceFiles.trash, isDirectory: true)
      func collect(_ url: URL, _ record: WorkspaceSearchIndex.Record, name: String,
        tabID: String? = nil, revision: UInt64? = nil) {
        record.collect(query, request: token, into: &found) {
          Result(url: url, displayName: name, documentHash: record.documentHash, revision: revision,
            entry: $0.preview(), markdownHash: record.markdownHash, tabID: tabID)
        }
      }
      for (url, document, manifest, tabID, name, draft, revision) in snapshots {
        if token.cancelled { return }
        if let trash, WorkspaceFiles.contains(url, in: trash) { continue }
        seen.insert(url.path)
        guard let record = try? index.live(document, manifest: manifest, name: name, draft: draft,
          tab: tabID, revision: revision, request: token) else { return }
        collect(url, record, name: name, tabID: tabID, revision: revision)
      }
      if token.cancelled { return }
      if let root {
        status = index.scan(root, legacy: legacyCacheDirectory, excluding: seen, privateRoot: privateDrafts,
          request: token, store: cache, progress: { [weak self] visited in
            DispatchQueue.main.async { [weak self] in
              guard let self, self.request === token, !token.cancelled, self.visible, self.searching else { return }
              self.summary.stringValue = NativeLanguage.current == "en"
                ? "Searching… \(visited) notes" : "正在搜索… 已检查 \(visited) 篇"
            }
          }) { source, record in
          collect(source, record, name: source.deletingPathExtension().lastPathComponent)
        }
      }
      if status.changed, !token.cancelled {
        // Do not mix results across an unmount or a replacement at the same path.
        DispatchQueue.main.async { [weak self] in
          guard let self, self.request === token, !token.cancelled else { return }
          self.stopWatching()
          self.schedule()
        }
        return
      }
      if !token.cancelled { index.finishScan() }
      if token.cancelled { return }
      let sorted = found.values, count = found.totalCount, skipped = status.skipped, scan = status
      DispatchQueue.main.async { [weak self] in
        guard let self, self.request === token, !token.cancelled, self.visible,
          (self.workspaceScope ? self.owner?.workspace : nil) == root else { return }
        self.searching = false
        self.results = sorted
        self.table.reloadData()
        if NativeLanguage.current == "en" {
          self.summary.stringValue = (sorted.isEmpty ? "No matches found" : "\(count) result" + (count == 1 ? "" : "s")
            + (count > sorted.count ? " (first \(sorted.count))" : "")) + (skipped > 0 ? " · Unreadable documents: \(skipped)" : "")
        } else {
          self.summary.stringValue =
          (sorted.isEmpty
            ? "没有找到匹配结果" : "\(count) 个结果" + (count > sorted.count ? "（显示前 \(sorted.count) 个）" : ""))
          + (skipped > 0 ? " · \(skipped) 个文档未能读取" : "")
        }
        if root != nil { self.updateIndexButton(scan) }
        if scan.unavailable {
          let detail = NativeLanguage.current == "en" ? "Workspace unavailable" : "工作空间不可用"
          self.summary.stringValue = sorted.isEmpty ? detail : detail + " · " + self.summary.stringValue
        }
        self.summary.toolTip = self.summary.stringValue
        if !sorted.isEmpty {
          self.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        if self.pendingActivation {
          self.pendingActivation = false
          if !self.composing && self.input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == query {
            self.activateResult()
          }
        }
      }
    }
  }
  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    SearchResultRow()
  }
  func numberOfRows(in tableView: NSTableView) -> Int { results.count }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    let result = results[row]
    let entry = result.entry
    let cell = NSView()
    let detail = NSTextField(
      labelWithString: NativeLanguage.text(entry.label) + " · " + result.displayName
        + (entry.match.matchedBy == "原文" ? "" : " · " + NativeLanguage.text(entry.match.matchedBy)))
    detail.font = .systemFont(ofSize: 11)
    detail.textColor = NativeTheme.color("text-soft")
    detail.lineBreakMode = .byTruncatingTail
    detail.toolTip = detail.stringValue
    let snippet = NSTextField(wrappingLabelWithString: entry.text)
    snippet.maximumNumberOfLines = 2
    snippet.toolTip = entry.text
    snippet.font = .systemFont(ofSize: 12)
    let source = entry.text as NSString
    let first = entry.match.ranges.first?.location ?? 0
    // Keep the first hit visible even when two lines are only a few glyphs wide.
    let leadingContext = max(0, min(24, Int((table.bounds.width - 26) / 13)))
    let start = max(0, first - leadingContext)
    let end = min(source.length, max(first + 60, 90))
    let range = source.rangeOfComposedCharacterSequences(
      for: NSRange(location: start, length: end - start))
    let prefix = range.location > 0 ? "…" : ""
    let string =
      prefix + source.substring(with: range) + (NSMaxRange(range) < source.length ? "…" : "")
    let attributed = NSMutableAttributedString(
      string: string,
      attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NativeTheme.color("text")])
    for hit in entry.match.ranges {
      let overlap = NSIntersectionRange(hit, range)
      if overlap.length > 0 {
        attributed.addAttribute(
          .backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.32),
          range: NSRange(
            location: overlap.location - range.location + prefix.utf16.count, length: overlap.length
          ))
      }
    }
    snippet.attributedStringValue = attributed
    for subview in [detail, snippet] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      detail.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
      detail.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -5),
      detail.topAnchor.constraint(equalTo: cell.topAnchor, constant: 7),
      snippet.leadingAnchor.constraint(equalTo: detail.leadingAnchor),
      snippet.trailingAnchor.constraint(equalTo: detail.trailingAnchor),
      snippet.topAnchor.constraint(equalTo: detail.bottomAnchor, constant: 5),
    ])
    return cell
  }
  @objc func activateResult() {
    guard !composing, results.indices.contains(table.selectedRow) else { return }
    owner?.jumpToSearchResult(results[table.selectedRow])
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector)
    -> Bool
  {
    guard !textView.hasMarkedText() else {
      pendingActivation = false
      return false
    }
    if commandSelector == #selector(NSResponder.insertTab(_:)), let owner {
      if scope.isEnabled { owner.window.makeFirstResponder(scope) }
      else { owner.window.makeFirstResponder(owner.editorInputTarget) }
      return true
    }
    if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
      owner?.window.makeFirstResponder(owner?.navigationCollapseButton)
      return true
    }
    if commandSelector == #selector(NSResponder.moveDown(_:))
      || commandSelector == #selector(NSResponder.moveUp(_:))
    {
      guard !results.isEmpty else { return true }
      let delta = commandSelector == #selector(NSResponder.moveDown(_:)) ? 1 : -1
      let index = (max(0, table.selectedRow) + delta + results.count) % results.count
      table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
      table.scrollRowToVisible(index)
      return true
    }
    if commandSelector == #selector(NSResponder.insertNewline(_:)) {
      if timer != nil || searching {
        pendingActivation = true
        if timer != nil { schedule(immediate: true) }
      } else {
        activateResult()
      }
      return true
    }
    if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
      owner?.hideSearch()
      return true
    }
    return false
  }
}

extension NativeApp {
  @objc func toggleWorkspaceSearch() {
    if searchSidebar.view.isHidden { showSearch() } else { hideSearch() }
  }
  @objc func showSearch() {
    calendarWorkspace?.close()
    documentFind.dismiss()
    focused?.unmarkText()
    showWorkspacePane()
    presentSearchPage()
    window.makeFirstResponder(searchSidebar.input)
  }
  func presentSearchPage() {
    searchSidebar.view.isHidden = false
    searchSidebar.updateScope()
    workspaceScroll?.isHidden = true
    workspaceHeaderView?.isHidden = true
    workspaceContentHeight?.constant = 0
    updateNavigationButtons()
    searchSidebar.schedule(immediate: true)
  }
  func hideSearch(focusEditor: Bool = true) {
    searchSidebar.suspendSearch()
    searchSidebar.view.isHidden = true
    workspaceScroll?.isHidden = false
    workspaceHeaderView?.isHidden = false
    workspaceContentHeight?.constant = -(workspaceHeaderView?.preferredHeight.constant ?? 30)
    workspaceHeaderView?.needsLayout = true
    updateNavigationButtons()
    guard focusEditor else { return }
    if let focused { window.makeFirstResponder(focused) }
    else if let card = mediaViews.first(where: { $0.path == selectedMediaPath }) { window.makeFirstResponder(card) }
    else { window.makeFirstResponder(textViews.first ?? window.contentView) }
  }
  func jumpToSearchResult(_ result: SearchSidebar.Result) {
    documentFind.dismiss()
    let query = searchSidebar.input.stringValue
    let entry = result.entry
    focused?.unmarkText()
    func matchesSource(_ session: Session) -> Bool {
      if let tabID = result.tabID { return session.tabID == tabID }
      if session.store.url.path == result.url.path { return true }
      let source = session.store.manifest["nativeImport"]
      return result.markdownHash != nil && source["sourcePath"].string == result.url.path
        && source["sourceMarkdownSHA256"].string == result.markdownHash
    }
    if let existing = sessions.first(where: matchesSource) {
      if let revision = result.revision, revision != existing.searchRevision {
        searchSidebar.schedule(immediate: true)
        return
      }
      if current !== existing {
        // First render can append an empty editor paragraph or relocate a
        // linked file. Only the latter can invalidate a hit in an existing node.
        let target = entry.path.isEmpty ? nil : existing.document.node(at: entry.path)
        activateSession(existing)
        if let revision = result.revision, revision != existing.searchRevision,
          let target, existing.document.node(at: entry.path) != target {
          searchSidebar.schedule(immediate: true)
          return
        }
      }
    } else if result.tabID == nil {
      open(result.url)
    }
    guard let session = current, matchesSource(session) else { searchSidebar.schedule(); return }
    session.searchQuery = query
    searchSidebar.input.stringValue = query
    searchSidebar.schedule()
    // The editable model can have a trailing paragraph, task IDs or lifted
    // media even on the very first open. Compare disk hits to the disk base,
    // but never apply a stale path to later edits.
    if result.revision == nil && result.markdownHash == nil
      && (session.store.searchDocumentHash != result.documentHash || session.dirty) {
      searchSidebar.schedule(immediate: true)
      return
    }
    if let card = mediaViews.first(where: { $0.path == entry.path }) {
      selectMedia(card.path)
      card.scrollToVisible(card.bounds)
      return
    }
    ensureParagraph(at: entry.path)
    let candidates = textViews.filter { view in
      entry.path.isEmpty || view.nodePath.starts(with: entry.path)
        || entry.path.starts(with: view.nodePath)
    }
    for text in candidates {
      if entry.kind == "attachment", let run = entry.path.last,
        text.nodePath == Array(entry.path.dropLast()) {
        let children = session.document.node(at: text.nodePath).children
        let offset = children.prefix(run).reduce(0) { $0 + DocumentModel.nodeSize($1) }
        let label = text.attributedString()
        var range = NSRange()
        if offset < label.length,
          label.attribute(.link, at: offset, longestEffectiveRange: &range,
            in: NSRange(location: 0, length: label.length)) as? String == entry.meta {
          restoreSelection(EditorSelection(path: text.nodePath, range: range))
          return
        }
      }
      if let range = entry.editorRange, result.markdownHash == nil, entry.path == text.nodePath,
        NSMaxRange(range) <= text.string.utf16.count {
        restoreSelection(EditorSelection(path: text.nodePath, range: range))
        return
      }
      if let matched = SearchEngine.match(text.string, query: query, kind: entry.kind) {
        let start = matched.ranges.first?.location ?? 0
        let end = matched.ranges.last.map(NSMaxRange) ?? min(text.string.utf16.count, start + 1)
        restoreSelection(
          EditorSelection(
            path: text.nodePath, range: NSRange(location: start, length: max(0, end - start))))
        return
      }
    }
    if let text = candidates.first {
      restoreSelection(EditorSelection(path: text.nodePath, range: NSRange(location: 0, length: 0)))
    }
  }
}
