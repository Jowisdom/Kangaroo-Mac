import AppKit
import KangarooCore

/// A name-only search. In particular, opening the palette must never read
/// note bodies, populate the attachment index or hydrate a Markdown file.
struct QuickOpenEntry {
  let title: String
  let url: URL?
  let tab: String?
  let recent: Bool
  let modified: Bool
  var identity: String { tab ?? url?.path ?? title }
  func parent(root: URL?, english: Bool) -> String {
    guard let url else { return "" }
    if let root, let relative = WorkspaceFiles.relative(url, to: root) {
      let folder = (relative as NSString).deletingLastPathComponent
      return folder.isEmpty ? (english ? "Workspace" : "工作空间") : folder.replacingOccurrences(of: "/", with: " / ")
    }
    return (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
  }

  init(session: Session) {
    tab = session.tabID
    title = session.title
    url = session.isUntitled ? nil : session.store.url.standardizedFileURL
    recent = false
    modified = session.dirty
  }
  init(url: URL, recent: Bool) {
    title = url.deletingPathExtension().lastPathComponent
    self.url = url.standardizedFileURL
    tab = nil
    self.recent = recent
    modified = false
  }

  static func scan(_ root: URL, excluding: Set<String>, privateRoot: URL?, request: SearchRequest,
                   batchInterval: TimeInterval = 0.45, progress: (([Self]) -> Void)? = nil)
    -> (files: [Self], partial: Bool) {
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]
    var files: [Self] = [], incomplete = false
    guard let original = WorkspaceSearchIndex.RootIdentity(root), !LegacyImport.isDocumentPackageDirectory(root),
      !root.pathComponents.contains(WorkspaceFiles.trash),
      !(privateRoot.map { WorkspaceFiles.contains(root, in: $0) } ?? false),
      let iterator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
        options: [.skipsHiddenFiles], errorHandler: { _, _ in incomplete = true; return !request.cancelled })
    else { return ([], true) }
    var emitted = 0, nextUpdate = ProcessInfo.processInfo.systemUptime + batchInterval
    while !request.cancelled, let next = iterator.nextObject() as? URL {
      autoreleasepool {
        let url = next.standardizedFileURL
        do {
          let values = try next.resourceValues(forKeys: keys)
          // Foundation does not descend through symlinks. Asking it to
          // skip a non-directory can suppress the *next* folder's children.
          guard values.isSymbolicLink != true else { return }
          let ext = url.pathExtension.lowercased()
          if values.isDirectory == true {
            let bundle = ext == "kangaroo" || ext == "textbundle"
            if url.lastPathComponent == WorkspaceFiles.trash ||
              (privateRoot.map { WorkspaceFiles.contains(url, in: $0) } ?? false) {
              iterator.skipDescendants()
              return
            }
            if bundle || values.isPackage == true || LegacyImport.isDocumentPackageDirectory(url) {
              iterator.skipDescendants()
            }
            guard bundle else { return }
          } else if values.isRegularFile != true || !LegacyImport.markdownExtensions.contains(ext) { return }
          if !excluding.contains(url.path) { files.append(Self(url: url, recent: false)) }
        } catch {
          if next.hasDirectoryPath { iterator.skipDescendants() }
          incomplete = true
        }
      }
      if let progress, files.count > emitted, ProcessInfo.processInfo.systemUptime >= nextUpdate {
        guard !request.cancelled, WorkspaceSearchIndex.RootIdentity(root) == original else { return ([], true) }
        progress(Array(files[emitted...]))
        emitted = files.count
        nextUpdate = ProcessInfo.processInfo.systemUptime + batchInterval
      }
    }
    guard !request.cancelled, WorkspaceSearchIndex.RootIdentity(root) == original else { return ([], true) }
    return (files, incomplete)
  }

  private func score(_ term: String, phonetic: SearchEngine.TitlePinyinQuery?, root: URL?) -> Int? {
    if term.isEmpty { return 0 }
    if let range = title.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) {
      if range.lowerBound == title.startIndex { return range.upperBound == title.endIndex ? 4 : 3 }
      return 2
    }
    if phonetic?.matches(title) == true { return 1 }
    if let url {
      let path = root.flatMap { WorkspaceFiles.relative(url, to: $0) } ?? url.path
      if path.localizedStandardContains(term) { return 0 }
    }
    return nil
  }

  static func filter(_ entries: [Self], query: String, root: URL?, request: SearchRequest) -> (items: [Self], count: Int) {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let phonetic = SearchEngine.TitlePinyinQuery(term)
    // Keep only the rows the user can see, even with a very broad query.
    var groups = Array(repeating: [Self](), count: 5)
    var count = 0
    for item in entries {
      if request.cancelled { return ([], 0) }
      if let value = item.score(term, phonetic: phonetic, root: root) {
        count += 1
        if groups[value].count < 80 { groups[value].append(item) }
      }
    }
    return (Array(groups.reversed().joined().prefix(80)), count)
  }
}

final class QuickOpenPanel: NSPanel, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
  private weak var app: NativeApp?
  private let root: URL?
  private let english: Bool
  private let scanRequest = SearchRequest()
  private var queryRequest: SearchRequest?
  private var entries: [QuickOpenEntry] = []
  private var requestedSelection: String?
  private(set) var results: [QuickOpenEntry] = []
  private(set) var scanning = false
  private(set) var filtering = false
  private var partial = false
  private var slow = false
  private var awaitingReturn = false
  private var closing = false
  private let status = NSTextField(labelWithString: "")
  private let empty = NSTextField(wrappingLabelWithString: "")
  let input = NSSearchField()
  let table = NSTableView()

  init(owner: NativeApp) {
    app = owner
    english = NativeLanguage.current == "en"
    root = owner.workspace?.standardizedFileURL
    let area = owner.window.contentView!.bounds
    let rect = NSRect(x: 0, y: 0, width: min(596, max(340, area.width - 50)), height: min(454, max(230, area.height - 76)))
    super.init(contentRect: rect, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    title = english ? "Quick Open" : "快速打开"
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    titlebarSeparatorStyle = .none
    backgroundColor = NativeTheme.color("editor-bg-start")
    appearance = owner.window.appearance
    let view = contentView!
    let scroll = NSScrollView()
    let cancel = NSButton(title: NativeLanguage.text("取消"), target: self, action: #selector(cancelOperation(_:)))
    cancel.bezelStyle = .rounded
    cancel.keyEquivalent = "\u{1b}"
    input.controlSize = .large
    input.font = .systemFont(ofSize: 16)
    input.placeholderString = english ? "Find a note by name or path" : "输入笔记名、拼音或路径"
    input.setAccessibilityLabel(title)
    input.delegate = self
    input.sendsSearchStringImmediately = true
    initialFirstResponder = input
    let column = NSTableColumn(identifier: .init("document"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.headerView = nil
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.style = .plain
    table.rowHeight = 49
    table.intercellSpacing = .zero
    table.backgroundColor = .clear
    table.allowsMultipleSelection = false
    table.delegate = self
    table.dataSource = self
    table.target = self
    table.action = #selector(chooseRow)
    table.setAccessibilityLabel(english ? "Notes" : "笔记")
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    let hints = NSTextField(labelWithString: english ? "↑ ↓   Navigate     ↩   Open" : "↑ ↓  选择     ↩  打开")
    for label in [hints, status, empty] {
      label.font = .systemFont(ofSize: label === empty ? 14 : 12)
      label.textColor = NativeTheme.readableInk(NativeTheme.color("text-soft"), on: backgroundColor)
      label.lineBreakMode = .byTruncatingTail
    }
    status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    empty.alignment = .center
    for child in [input, cancel, scroll, hints, status, empty] as [NSView] {
      view.addSubview(child)
      child.translatesAutoresizingMaskIntoConstraints = false
    }
    NSLayoutConstraint.activate([
      input.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      input.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
      input.heightAnchor.constraint(equalToConstant: 33),
      input.trailingAnchor.constraint(equalTo: cancel.leadingAnchor, constant: -10),
      cancel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
      cancel.centerYAnchor.constraint(equalTo: input.centerYAnchor),
      scroll.topAnchor.constraint(equalTo: input.bottomAnchor, constant: 12),
      scroll.leadingAnchor.constraint(equalTo: input.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: cancel.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -10),
      empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
      empty.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
      empty.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
      status.leadingAnchor.constraint(equalTo: input.leadingAnchor, constant: 4),
      status.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
      hints.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -4),
      hints.centerYAnchor.constraint(equalTo: status.centerYAnchor),
      status.trailingAnchor.constraint(lessThanOrEqualTo: hints.leadingAnchor, constant: -10)
    ])
    view.layoutSubtreeIfNeeded()
    table.sizeToFit()
  }

  func present() {
    guard let app else { return }
    let current = app.current
    let tabs = app.sessions.filter { $0 !== current } + [current].compactMap { $0 }
    entries = tabs.map(QuickOpenEntry.init(session:))
    var seen = Set(entries.compactMap { $0.url?.path })
    for url in app.recentDocumentURLs where seen.insert(url.path).inserted {
      entries.append(QuickOpenEntry(url: url, recent: true))
    }
    app.window.beginSheet(self) { [weak app, weak self] _ in
      guard let app, let self, app.quickOpenPanel === self else { return }
      app.quickOpenPanel = nil
      self.scanRequest.cancel()
      self.queryRequest?.cancel()
      guard !app.rendererClosed, let chosen = self.choice else { return }
      if let tab = chosen.tab {
        guard let session = app.sessions.first(where: { $0.tabID == tab }) else { return }
        app.calendarWorkspace?.close()
        app.activateSession(session)
      } else if let url = chosen.url, chosen.recent || self.root == app.workspace?.standardizedFileURL {
        app.openRecentDocument(at: url)
      }
    }
    makeFirstResponder(input)
    scanning = root != nil
    refresh(reset: true)
    guard let root else { return }
    let token = scanRequest, privateRoot = app.draftRecoveryRoot?.standardizedFileURL
    let excluded = seen
    let initialEntries = entries
    // Keep useful results from large or slow workspaces. Expire a deferred
    // Return instead of opening an unexpected note many seconds later.
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
      guard let self, self.scanning, !token.cancelled else { return }
      self.slow = true
      self.awaitingReturn = false
      self.refresh(reset: false)
    }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let found = QuickOpenEntry.scan(root, excluding: excluded, privateRoot: privateRoot, request: token) { batch in
        DispatchQueue.main.async { [weak self] in
          guard let self, !token.cancelled, self.scanning else { return }
          self.entries += batch
          if !self.filtering { self.refresh(reset: false) }
        }
      }
      guard !token.cancelled else { return }
      let ordered = found.files.sorted { lhs, rhs in
        let order = lhs.title.localizedStandardCompare(rhs.title)
        if order != .orderedSame { return order == .orderedAscending }
        return (lhs.url?.path ?? "") < (rhs.url?.path ?? "")
      }
      DispatchQueue.main.async {
        guard let self, !token.cancelled else { return }
        self.partial = found.partial
        self.scanning = false
        self.entries = initialEntries + ordered
        self.refresh(reset: false)
      }
    }
  }

  private var choice: QuickOpenEntry?
  private func finish(_ result: QuickOpenEntry?) {
    guard !closing else { return }
    closing = true
    queryRequest?.cancel()
    scanRequest.cancel()
    choice = result
    sheetParent?.endSheet(self)
  }
  override func cancelOperation(_ sender: Any?) { finish(nil) }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection([.control,.command,.option,.shift]) == .command,
      ["w", "p"].contains(event.charactersIgnoringModifiers ?? "") {
      finish(nil)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, (firstResponder as? NSTextView)?.hasMarkedText() != true,
      event.modifierFlags.intersection([.control,.command,.option,.shift]).isEmpty {
      switch event.keyCode {
      case 53: finish(nil); return
      case 36, 76: accept(); return
      case 125, 126:
        guard !filtering, !results.isEmpty else { NSSound.beep(); return }
        let index = (table.selectedRow + (event.keyCode == 125 ? 1 : -1) + results.count) % results.count
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
        requestedSelection = results[index].identity
        return
      default: break
      }
    }
    super.sendEvent(event)
  }

  func controlTextDidChange(_ notification: Notification) {
    awaitingReturn = false
    refresh(reset: true)
  }
  func refresh(reset: Bool) {
    if reset { requestedSelection = nil }
    queryRequest?.cancel()
    let token = SearchRequest()
    queryRequest = token
    filtering = true
    let query = input.stringValue, snapshot = entries
    let apply: ((items: [QuickOpenEntry], count: Int)) -> Void = { [weak self] output in
      guard let self, !token.cancelled, !self.closing else { return }
      self.filtering = false
      self.results = output.items
      self.table.reloadData()
      if !output.items.isEmpty {
        let row = output.items.firstIndex { $0.identity == self.requestedSelection } ?? 0
        self.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        self.table.scrollRowToVisible(row)
      }
      self.empty.isHidden = !output.items.isEmpty
      self.empty.stringValue = self.scanning ? (self.english ? "Looking in workspace…" : "正在查找工作空间中的笔记…")
        : query.isEmpty ? (self.english ? "Open a note or workspace to get started." : "打开文档或工作空间后，可在这里快速切换。")
        : (self.english ? "No matching notes" : "没有找到匹配的笔记")
      let count = output.count > 80 ? "80 / \(output.count)" : "\(output.count)"
      let summary = self.english ? (output.count == 1 ? "1 note" : "\(count) notes") : "\(count) 份笔记"
      let scanningText = self.slow ? (self.english ? " · Still searching folders…" : " · 仍在读取目录…")
        : (self.english ? " · Searching…" : " · 搜索中…")
      self.status.stringValue = summary + (self.scanning ? scanningText
        : self.partial ? (self.english ? " · Some folders unavailable" : " · 部分目录不可用") : "")
      if self.awaitingReturn { self.accept() }
      if !self.closing && self.scanning && snapshot.count != self.entries.count { self.refresh(reset: false) }
    }
    if query.isEmpty { apply((Array(entries.prefix(80)), entries.count)); return }
    status.stringValue = english ? "Searching…" : "搜索中…"
    let root = self.root
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.055) {
      guard !token.cancelled else { return }
      let output = QuickOpenEntry.filter(snapshot, query: query, root: root, request: token)
      DispatchQueue.main.async { apply(output) }
    }
  }
  @objc private func chooseRow() {
    guard !filtering, results.indices.contains(table.clickedRow) else { return }
    finish(results[table.clickedRow])
  }
  func accept() {
    guard (input.currentEditor() as? NSTextView)?.hasMarkedText() != true else {
      awaitingReturn = false
      return
    }
    if filtering || (scanning && !slow && results.isEmpty) {
      awaitingReturn = true
      return
    }
    awaitingReturn = false
    guard results.indices.contains(table.selectedRow) else { NSSound.beep(); return }
    finish(results[table.selectedRow])
  }

  func numberOfRows(in tableView: NSTableView) -> Int { results.count }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard results.indices.contains(row) else { return nil }
    let entry = results[row]
    let cell = QuickOpenCell()
    cell.set(entry, root: root, english: english)
    return cell
  }
}

private final class QuickOpenCell: NSTableCellView {
  private let icon = NSImageView()
  private let name = NSTextField(labelWithString: "")
  private let detail = NSTextField(labelWithString: "")
  private let category = NSTextField(labelWithString: "")

  func set(_ item: QuickOpenEntry, root: URL?, english: Bool) {
    let text = NativeTheme.color("text"), soft = NativeTheme.color("text-soft")
    let symbol = item.url == nil ? "square.and.pencil" : item.url?.pathExtension.lowercased() == "kangaroo" ? "doc.text" : "doc.plaintext"
    icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    icon.contentTintColor = soft
    name.stringValue = item.title + (item.modified ? " •" : "")
    name.font = .systemFont(ofSize: 14, weight: .medium)
    name.textColor = text
    let folder = item.parent(root: root, english: english)
    detail.stringValue = item.url.map { url in
      folder + (item.tab != nil || item.recent ? "  ·  ." + url.pathExtension : "")
    } ?? (english ? "Unsaved draft" : "未保存的草稿")
    detail.lineBreakMode = .byTruncatingMiddle
    name.lineBreakMode = .byTruncatingTail
    category.stringValue = item.tab != nil ? (english ? "Open" : "已打开") :
      item.recent ? (english ? "Recent" : "最近") : item.url?.pathExtension.lowercased() == "kangaroo" ? "Kangaroo" :
      item.url?.pathExtension.lowercased() == "textbundle" ? "TextBundle" : "Markdown"
    for label in [detail, category] {
      label.textColor = soft
      label.font = .systemFont(ofSize: 11.5)
    }
    toolTip = item.url?.path ?? item.title
    setAccessibilityLabel([name.stringValue, detail.stringValue, category.stringValue].joined(separator: ", "))
    for view in [icon, name, detail, category] as [NSView] { addSubview(view) }
  }
  override var backgroundStyle: NSView.BackgroundStyle {
    didSet {
      let active = backgroundStyle == .emphasized
      name.textColor = active ? .alternateSelectedControlTextColor : NativeTheme.color("text")
      for label in [detail, category] { label.textColor = active ? .alternateSelectedControlTextColor : NativeTheme.color("text-soft") }
      icon.contentTintColor = name.textColor
    }
  }
  override func layout() {
    super.layout()
    icon.frame = NSRect(x: 9, y: 14, width: 20, height: 20)
    let cap = ceil(category.intrinsicContentSize.width)
    let textWidth = max(1, bounds.width - cap - 64)
    name.frame = NSRect(x: 41, y: isFlipped ? 4 : 25, width: textWidth, height: 19)
    detail.frame = NSRect(x: 41, y: isFlipped ? 26 : 5, width: textWidth, height: 17)
    category.frame = NSRect(x: bounds.width - cap - 10, y: 16, width: cap, height: 17)
  }
}

extension NativeApp {
  @objc func showQuickOpen() {
    guard !terminationRequestPending, !windowCloseRequestPending, window?.attachedSheet == nil,
      pendingComposition == nil, (window?.firstResponder as? NSTextView)?.hasMarkedText() != true,
      quickOpenPanel == nil else { return }
    let host = revealAppWindow()
    if host !== self { host.showQuickOpen(); return }
    let panel = QuickOpenPanel(owner: self)
    quickOpenPanel = panel
    panel.present()
  }
}
