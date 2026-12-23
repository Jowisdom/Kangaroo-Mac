import AppKit
import KangarooCore

enum TabCloseDecision { case save, discard, cancel }

final class TabStripScrollView: NSScrollView {
  override func scrollWheel(with event: NSEvent) {
    // The original tab strip hides its scrollbar. Support both trackpads and
    // ordinary vertical mouse wheels without scrolling the document below it.
    let delta =
      abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
      ? event.scrollingDeltaX : event.scrollingDeltaY
    scrollTabs(by: -delta * (event.hasPreciseScrollingDeltas ? 1 : 14))
  }
  // AppKit repeats draggingUpdated while the pointer is stationary.
  // Use the clip view so the drag never scrolls the editor underneath.
  func scrollDrag(at point: NSPoint) {
    let viewport = contentView.convert(contentView.bounds, to: nil)
    guard viewport.contains(point) else { return }
    let zone = min(36, viewport.width / 4)
    let edge = min(point.x - viewport.minX, viewport.maxX - point.x)
    guard edge < zone else { return }
    let speed = 2 + 16 * (1 - edge / zone)
    scrollTabs(by: point.x < viewport.midX ? -speed : speed)
  }
  func scrollTabs(by delta: CGFloat) {
    let limit = max(0, (documentView?.frame.width ?? 0) - contentView.bounds.width)
    contentView.scroll(to: NSPoint(x: min(limit, max(0, contentView.bounds.minX + delta)), y: 0))
    reflectScrolledClipView(contentView)
  }
  override func layout() {
    super.layout()
    guard let stack = documentView as? NSStackView else { return }
    let size = NSSize(
      width: max(contentView.bounds.width, width(perTab: ThemeTabButton.minimumWidth)), height: contentView.bounds.height)
    if stack.frame.size != size { stack.setFrameSize(size) }
  }
  var documentWidth: CGFloat { width(perTab: ThemeTabButton.preferredWidth) }
  private func width(perTab: CGFloat) -> CGFloat {
    guard let stack = documentView as? NSStackView, !stack.arrangedSubviews.isEmpty else { return 0 }
    let count = CGFloat(stack.arrangedSubviews.count)
    return stack.edgeInsets.left + stack.edgeInsets.right + count * perTab + (count - 1) * stack.spacing
  }
}

extension NativeApp {
  static let pinnedTabsKey = "native.tabs.pinned.v1"
  func captureTabState() {
    focused?.unmarkText()
    if let session = current { flushDraftCheckpoint(session) }
    if let session = current, session.attachmentLocations.pendingSave { beginAutomaticSave(session) }
    current?.editorSelection = selection()
    current?.scrollPosition = editorScroll.contentView.bounds.origin
    current?.discardTextIndex()
    window?.makeFirstResponder(nil)
  }
  func restoreTabState() {
    guard let session = current else { return }
    // The saved viewport can be far from the caret. Scroll only once.
    restoreSelection(session.editorSelection, reveal: false)
    window.contentView?.layoutSubtreeIfNeeded()
    editorScroll.contentView.scroll(to: session.scrollPosition)
    editorScroll.reflectScrolledClipView(editorScroll.contentView)
    revealCurrentTab()
  }
  func activateSession(_ session: Session) {
    guard let index = sessions.firstIndex(where: { $0 === session }) else { return }
    if current === session {
      revealCurrentTab()
      return
    }
    let previous = current
    captureTabState()
    activeIndex = index
    render(switchingFrom: previous)
    restoreTabState()
    syncWorkspaceEntry(to: current)
  }
  var currentTabButton: ThemeTabButton? {
    tabs.arrangedSubviews.compactMap { $0 as? ThemeTabButton }.first { $0.session === current }
  }
  func revealCurrentTab() {
    tabs.layoutSubtreeIfNeeded()
    tabScroll.layoutSubtreeIfNeeded()
    if let button = currentTabButton {
      button.scrollToVisible(button.bounds)
    }
  }
  func renderTabs(reusingButtons: Bool = false) {
    normalizeTabOrder()
    if reusingButtons, tabs.arrangedSubviews.count == sessions.count,
      zip(tabs.arrangedSubviews, sessions).allSatisfy({ ($0 as? ThemeTabButton)?.session === $1 })
    {
      for case let button as ThemeTabButton in tabs.arrangedSubviews {
        let active = button.session === current
        guard active != (button.state == .on) else { continue }
        button.state = active ? .on : .off
        button.font = typography.ui(12, bold: active)
      }
      return
    }
    clear(tabs)
    for session in sessions {
      let button = ThemeTabButton(
        title: session.title, target: self, action: #selector(selectTab(_:)))
      button.owner = self
      button.session = session
      button.bezelStyle = .recessed
      button.isBordered = false
      button.font = typography.ui(12, bold: session === current)
      button.state = session === current ? .on : .off
      button.toolTip =
        session.title + "\n" + (session.isUntitled ? NativeLanguage.text("未保存文档") : session.store.url.path)
      button.setAccessibilityLabel(
        session.title + (session.dirty ? " · " + NativeLanguage.text("未保存") : "") + (session.pinned ? " · " + NativeLanguage.text("已固定") : ""))
      button.configureTabControls()
      tabs.addArrangedSubview(button)
    }
    tabViewportWidth.constant = tabScroll.documentWidth
    tabScroll.needsLayout = true
  }
  func refreshTabIndicators() {
    for button in tabs.arrangedSubviews.compactMap({ $0 as? ThemeTabButton }) {
      guard let session = button.session else { continue }
      if button.title != session.title {
        button.title = session.title
        button.refreshCloseLabel()
        button.invalidateIntrinsicContentSize()
        tabScroll.needsLayout = true
      }
      button.toolTip =
        session.title + "\n" + (session.isUntitled ? NativeLanguage.text("未保存文档") : session.store.url.path)
      button.needsDisplay = true
      button.setAccessibilityLabel(
        session.title + (session.dirty ? " · " + NativeLanguage.text("未保存") : "") + (session.pinned ? " · " + NativeLanguage.text("已固定") : ""))
    }
    tabViewportWidth.constant = tabScroll.documentWidth
  }
  func askToClose(_ session: Session) -> TabCloseDecision { askToClose(session,action: "关闭标签页") }
  func closePrompt(_ session: Session, action: String) -> NSAlert {
    let alert = NSAlert()
    alert.alertStyle = .warning
    let english = NativeLanguage.current == "en"
    alert.messageText = english ? "Save changes to “" + session.title + "” before closing?"
      : "“" + session.title + "”尚未保存，确定要" + action + "吗？"
    alert.informativeText = english ? "If you don’t save, your changes will be lost."
      : "如果不保存，本次更改将丢失。"
    if session.saveConflict {
      alert.informativeText = english
        ? "This file changed on disk. Save a separate copy to keep your edits."
        : "磁盘上的文档已更改。另存为副本可以保留你的修改。"
    }
    alert.addButton(withTitle: NativeLanguage.text(session.saveConflict ? "另存为…" : "保存")).keyEquivalent = "\r"
    let discard = alert.addButton(withTitle: NativeLanguage.text("不保存"))
    discard.hasDestructiveAction = true
    discard.keyEquivalent = ""
    alert.addButton(withTitle: NativeLanguage.text("取消")).keyEquivalent = "\u{1b}"
    return alert
  }
  func askToClose(_ session: Session, action: String) -> TabCloseDecision {
    switch closePrompt(session, action: action).runModal() {
    case .alertFirstButtonReturn: return .save
    case .alertSecondButtonReturn: return .discard
    default: return .cancel
    }
  }
  /// Validate every close before removing any tab. A cancel or failed save keeps
  /// all targeted sessions (and their in-memory attachments) available.
  func prepareToClose(_ targets: [Session], decision: ((Session) -> TabCloseDecision)? = nil) throws
    -> Bool
  {
    try withAutomaticSavingSuspended {
      try prepareToCloseNow(targets, decision: decision)
    }
  }
  private func prepareToCloseNow(_ targets: [Session], decision: ((Session) -> TabCloseDecision)?)
    throws -> Bool
  {
    for session in targets { try requireAutomaticSaveFinished(session) }
    captureTabState()
    var discarded: [String: (UInt64, AssetTree)] = [:]
    for session in targets where session.dirty {
      let reviewed = (session.searchRevision, session.stagedTree)
      switch (decision ?? askToClose)(session) {
      case .save:
        do {
          guard try saveFromEditor(session), !session.dirty else {
            restoreTabState()
            refreshTitle()
            return false
          }
        } catch {
          throw BundleFailure("“\(session.title)”保存失败：" + error.localizedDescription)
        }
      case .discard: discarded[session.tabID] = reviewed
      case .cancel:
        restoreTabState()
        refreshTitle()
        return false
      }
    }
    // A later confirmation panel may have allowed an earlier tab to change.
    // A discard belongs to exactly the revision the user saw.
    for session in targets where session.dirty {
      guard let reviewed = discarded[session.tabID], reviewed.0 == session.searchRevision,
        reviewed.1 == session.stagedTree else {
        restoreTabState()
        refreshTitle()
        return false
      }
    }
    refreshTitle()
    return true
  }
  @discardableResult func closeSessions(
    _ targets: [Session], remember: Bool = true, decision: ((Session) -> TabCloseDecision)? = nil
  ) throws -> Bool {
    let targets = targets.filter { target in sessions.contains { $0 === target } }
    guard !targets.isEmpty else { return true }
    let previous = current
    let previousIndex = activeIndex
    do {
      guard try prepareToClose(targets, decision: decision) else { return false }
    } catch {
      restoreTabState()
      throw error
    }
    if let preview = mediaPreview, targets.contains(where: { $0 === preview.session }) {
      preview.close()
    }
    if let editor = mathEditor, targets.contains(where: { $0 === editor.documentSession }) {
      editor.close()
    }
    if targets.contains(where: { $0 === current }) { formatPopover?.close() }
    if remember { rememberClosedTabs(targets) }
    sessions.removeAll { candidate in targets.contains { $0 === candidate } }
    if sessions.isEmpty { endWritingFocus() }
    targets.forEach { $0.releaseEditorResources() }
    activeIndex =
      previous.flatMap { active in sessions.firstIndex { $0 === active } }
      ?? min(previousIndex, max(0, sessions.count - 1))
    persistPinnedTabs()
    render(switchingFrom: previous === current ? previous : nil)
    restoreTabState()
    return true
  }

  /// Record only published paths after the entire close has been approved.
  /// Reopening reads disk again, never an undo snapshot or a discarded draft.
  private func rememberClosedTabs(_ targets: [Session]) {
    for session in targets where !session.isUntitled {
      let url = session.store.url.standardizedFileURL
      if let drafts = draftRecoveryRoot, WorkspaceFiles.contains(url, in: drafts) { continue }
      guard url.pathExtension.lowercased() == "kangaroo" || session.store.isMarkdownFile else { continue }
      recentlyClosedTabs.removeAll { $0.path == url.path }
      recentlyClosedTabs.append(url)
    }
    recentlyClosedTabs = Array(recentlyClosedTabs.suffix(10))
  }

  private func isSavedTabPath(_ url: URL) -> Bool {
    let ext = url.pathExtension.lowercased()
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
      let kind = attributes[.type] as? FileAttributeType else { return false }
    if ext == "kangaroo" { return kind == .typeDirectory && WorkspaceFiles.isBundle(url) }
    return kind == .typeRegular && LegacyImport.markdownExtensions.contains(ext)
  }

  // Menu validation is frequent. Check network volumes and path aliases only
  // when the user invokes the command, not on every menu update.
  var canReopenClosedTab: Bool {
    guard !recentlyClosedTabs.isEmpty, !terminationApproved, !terminationRequestPending,
      !windowCloseRequestPending, !saveActionInProgress else { return false }
    let open = Set(sessions.map { $0.store.url.path })
    return recentlyClosedTabs.contains { !open.contains($0.path) }
  }

  @objc func reopenClosedTab() {
    guard canReopenClosedTab else { return }
    if rendererClosed { revealAppWindow().reopenClosedTab(); return }
    let openPaths = Set(sessions.map { $0.store.url.resolvingSymlinksInPath().path })
    var missing = false
    while let url = recentlyClosedTabs.popLast() {
      if openPaths.contains(url.resolvingSymlinksInPath().path) { continue }
      guard isSavedTabPath(url) else { missing = true; continue }
      open(url)
      return
    }
    if missing && status.superview?.isHidden == true {
      updateDocumentStatus(NativeLanguage.current == "en"
        ? "The recently closed files are no longer available." : "最近关闭的文档已移动或暂时无法访问。")
    }
  }

  @objc func closeCurrentTab() {
    if let key = NSApp.keyWindow, key !== window {
      key.performClose(nil)
      return
    }
    if let calendarWorkspace { calendarWorkspace.close(); return }
    guard let session = current else { return }
    closeTab(session)
  }
  func closeTab(_ session: Session) {
    performAfterAutomaticSaves {
      do { _ = try self.closeSessions([session]) } catch { self.show(error) }
    }
  }
  @objc func nextTab() { cycleTab(1) }
  @objc func previousTab() { cycleTab(-1) }
  func cycleTab(_ delta: Int) {
    // Hidden Window menu shortcuts bypass NSMenuItemValidation.
    guard !helpIsKeyWindow, quickOpenPanel == nil, sessions.count > 1 else { return }
    calendarWorkspace?.close()
    activateSession(sessions[(activeIndex + delta + sessions.count) % sessions.count])
  }
  func persistPinnedTabs() {
    var paths = sessions.filter { $0.pinned && !$0.isUntitled }.map { $0.store.url.path }
    // A disconnected disk must not cost the user their pins, even if they
    // pin or close other notes before reconnecting it.
    for pin in unavailablePins where !paths.contains(pin.path) {
      paths.insert(pin.path, at: min(pin.index, paths.count))
    }
    tabPreferences.set(paths, forKey: Self.pinnedTabsKey)
  }
  func normalizeTabOrder() {
    let active = current
    // The original keeps a pinned untitled tab in its current position among
    // unpinned tabs until first save gives it a persistent file path.
    sessions =
      sessions.filter { $0.pinned && !$0.isUntitled }
      + sessions.filter { !$0.pinned || $0.isUntitled }
    activeIndex = active.flatMap { active in sessions.firstIndex { $0 === active } } ?? 0
  }
  func setPinned(_ session: Session, _ value: Bool) {
    guard sessions.contains(where: { $0 === session }) else { return }
    let active = current
    session.pinned = value
    normalizeTabOrder()
    activeIndex = active.flatMap { active in sessions.firstIndex { $0 === active } } ?? 0
    persistPinnedTabs()
    renderTabs()
    revealCurrentTab()
  }
  @discardableResult func moveTab(
    _ source: Session, before target: Session, placeAfter: Bool = false
  ) -> Bool {
    guard source !== target, !source.pinned, !target.pinned,
      sessions.contains(where: { $0 === source }), sessions.contains(where: { $0 === target })
    else { return false }
    let active = current
    sessions.removeAll { $0 === source }
    let index = sessions.firstIndex { $0 === target }!
    sessions.insert(source, at: index + (placeAfter ? 1 : 0))
    activeIndex = active.flatMap { active in sessions.firstIndex { $0 === active } } ?? 0
    renderTabs()
    revealCurrentTab()
    return true
  }
  func restorePinnedTabs() {
    let paths = tabPreferences.stringArray(forKey: Self.pinnedTabsKey) ?? []
    unavailablePins.removeAll()
    var seen = Set<String>()
    for path in paths {
      let url = URL(fileURLWithPath: path).standardizedFileURL
      let markdown = LegacyImport.markdownExtensions.contains(url.pathExtension.lowercased())
      guard path.hasPrefix("/"), !path.contains("\0"), markdown || url.pathExtension.lowercased() == "kangaroo",
        !DraftRecovery.contains(url, in: draftRecoveryRoot),
        seen.insert(url.path).inserted
      else { continue }
      // Drop a vanished file in a reachable folder as before. Preserve
      // the pin when even its parent folder is temporarily unavailable.
      if !FileManager.default.fileExists(atPath: url.path) {
        if !FileManager.default.isReadableFile(atPath: url.deletingLastPathComponent().path) {
          unavailablePins.append((seen.count - 1, url.path))
        }
        continue
      }
      do {
        let session =
          try sessions.first { $0.store.url.path == url.path } ?? Session(markdown ? BundleStore.openMarkdown(url) : BundleStore(url: url))
        session.pinned = true
        if !sessions.contains(where: { $0 === session }) { sessions.append(session) }
      } catch { unavailablePins.append((seen.count - 1, url.path)) }
    }
    let restored = sessions.filter(\.pinned)
    sessions = restored + sessions.filter { !$0.pinned }
    activeIndex = max(0, restored.count - 1)
    persistPinnedTabs()
    render()
    restoreTabState()
    if !unavailablePins.isEmpty {
      let names = unavailablePins.map { URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent }
      updateDocumentStatus(NativeLanguage.current == "en"
        ? "Pinned files unavailable. Will retry at launch. " + names.joined(separator: ", ")
        : "固定标签暂时无法打开，下次启动会重试。 " + names.joined(separator: "、"))
    }
  }
  func tabMenu(for session: Session) -> NSMenu {
    let menu = NSMenu()
    for (title, command) in [
      (session.pinned ? "取消固定标签页" : "固定标签页", "pin"), ("关闭标签页", "close"), ("关闭其他标签页", "others"),
      ("导入工作空间", "importMarkdown"), ("在目录树中显示", "revealWorkspace"), ("在 Finder 中显示", "reveal"),
      (NativeLanguage.current == "en" ? "Export Markdown…" : "导出为 Markdown…", "exportMarkdown"),
      ("导出为 HTML 单文件", "exportHTML"), ("导出为 PDF", "exportPDF"),
    ] {
      if command == "importMarkdown" && !session.store.isMarkdownFile { continue }
      if command == "reveal" && session.isUntitled { continue }
      if command == "revealWorkspace", session.isUntitled ||
        !(workspace.map { WorkspaceFiles.contains(session.store.url, in: $0) } ?? false) { continue }
      let item = menu.addItem(
        withTitle: NativeLanguage.text(title), action: #selector(tabMenuAction(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = session
      item.identifier = NSUserInterfaceItemIdentifier(command)
    }
    return menu
  }
  @objc func tabMenuAction(_ item: NSMenuItem) {
    guard let session = item.representedObject as? Session,
      sessions.contains(where: { $0 === session })
    else { return }
    switch item.identifier?.rawValue {
    case "exportMarkdown": exportDocument(session, format: .markdown)
    case "exportHTML": exportDocument(session, format: .html)
    case "exportPDF": exportDocument(session, format: .pdf)
    case "importMarkdown":
      performAfterAutomaticSaves {
        do { try self.importMarkdownTab(session) } catch { self.show(error) }
      }
    case "pin": setPinned(session, !session.pinned)
    case "close": closeTab(session)
    case "others":
      activateSession(session)
      let targets = sessions.filter { $0 !== session && !$0.pinned }
      performAfterAutomaticSaves {
        do { _ = try self.closeSessions(targets) } catch { self.show(error) }
      }
    case "revealWorkspace":
      hideSearch()
      revealWorkspaceEntry(session.store.url)
    case "reveal":
      if !session.isUntitled { NSWorkspace.shared.activateFileViewerSelecting([session.store.url]) }
    default: break
    }
  }
}

/// Keep TextKit layout for the two most recent inactive notes. The document
/// snapshot shares storage until an edit and detects changes made in another tab.
struct TabEditor {
  let id: String
  let document: JSONValue
  let theme = NativeTheme.current.id
  let language = NativeLanguage.current
  let typography: EditorTypography
  let blocks: NSStackView
  let sidebar: CachedAttachmentList?
  let media: [NativeMediaCard]
  let position: MediaPosition
  let texts: [BlockTextView]
  let pages: [ParagraphPage]
  let tables: [[Int]: NativeTableGridView]
  let containers: [[Int]: NSView]
}

extension NativeApp {
  func prepareEditor(switchingFrom previous: Session?) -> TabEditor? {
    let restored: TabEditor?
    if let previous {
      for card in mediaViews where card.kind == "video" { card.detachPlayingVideo(into: previous) }
    }
    if let previous, let current, previous !== current {
      restored = takeEditor(for: current)
      parkEditor(for: previous)
      blocks = restored?.blocks ?? EditorPage.makeBlocks()
      editorPage.attach(blocks)
    } else {
      restored = nil
      mediaViews.forEach { $0.stop() }
      recentEditors.removeAll { entry in
        guard entry.id == current?.tabID || !sessions.contains(where: { $0.tabID == entry.id }) else { return false }
        entry.blocks.removeFromSuperview()
        return true
      }
      clear(blocks)
    }
    mediaViews = restored?.media ?? []
    mediaViews.forEach { $0.resume() }
    tableViews = restored?.tables ?? [:]
    formulaGapContainers = restored?.containers ?? [:]
    textViews = restored?.texts ?? []
    paragraphPages = restored?.pages ?? []
    return restored
  }

  private func takeEditor(for session: Session) -> TabEditor? {
    guard let index = recentEditors.firstIndex(where: { $0.id == session.tabID }) else { return nil }
    let editor = recentEditors.remove(at: index)
    guard session.store.warning == nil, editor.document == session.document,
      editor.theme == NativeTheme.current.id, editor.language == NativeLanguage.current,
      editor.typography == typography, editor.position == mediaPosition,
      (editor.media.isEmpty || !session.hasPendingMedia),
      editor.media.allSatisfy({ $0.matchesFile(in: session.store.resourceRoot) }) else {
      editor.blocks.removeFromSuperview()
      return nil
    }
    return editor
  }

  private func parkEditor(for session: Session) {
    // Only cache local, committed media. Revalidate paths and file identities
    // before reuse. Remote downloads and draft previews keep their normal teardown.
    guard session.store.warning == nil, mediaViews.count <= 256,
      mediaViews.isEmpty || !session.hasPendingMedia,
      mediaViews.allSatisfy({ !$0.isRemote && $0.attachmentPath != nil && $0.fileState != nil }),
      textViews.count <= 256, blocks.arrangedSubviews.count <= 256 else {
      mediaViews.forEach { $0.stop() }
      blocks.removeFromSuperview()
      return
    }
    mediaViews.forEach { $0.park() }
    blocks.isHidden = true
    recentEditors.append(TabEditor(id: session.tabID, document: session.document,
      typography: typography, blocks: blocks, sidebar: parkAttachmentList(for: session),
      media: mediaViews, position: mediaPosition,
      texts: textViews, pages: paragraphPages,
      tables: tableViews, containers: formulaGapContainers))
    if recentEditors.count > 2 { recentEditors.removeFirst().blocks.removeFromSuperview() }
  }
}

private extension Session {
  var hasPendingMedia: Bool {
    guard !stagedAssets.isEmpty || !stagedDirectories.isEmpty else { return false }
    let staged = stagedTree
    return !staged.files.isEmpty || !staged.directories.isEmpty
  }
}
