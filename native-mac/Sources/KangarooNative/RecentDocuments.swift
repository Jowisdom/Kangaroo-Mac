import AppKit
import KangarooCore

/// File metadata is checked only after an explicit open. A stalled volume
/// must not block the main thread, or steal focus after the user moved on.
final class RecentDocumentAccess {
  #if !KANGAROO_DISTRIBUTION
  var fixtureURLs: [URL] = []
  var confirmClear: (() -> Bool)?
  #endif
  private let queue: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "Kangaroo.RecentDocuments"
    queue.maxConcurrentOperationCount = 2
    queue.qualityOfService = .userInitiated
    return queue
  }()
  private var request: UUID?
  private(set) var pendingURL: URL?

  func cancel() {
    request = nil
    pendingURL = nil
    queue.cancelAllOperations()
  }

  func check(_ url: URL, completion: @escaping (Bool) -> Void) {
    cancel()
    let id = UUID()
    request = id
    pendingURL = url
    let finish: (Bool) -> Void = { [weak self] available in
      guard let self, self.request == id else { return }
      self.cancel()
      completion(available)
    }
    queue.addOperation {
      let fm = FileManager.default
      let package = ["kangaroo", "textbundle"].contains(url.pathExtension.lowercased())
      let attributes = try? fm.attributesOfItem(atPath: url.path)
      let kind = attributes?[.type] as? FileAttributeType
      let available = kind == (package ? .typeDirectory : .typeRegular) && fm.isReadableFile(atPath: url.path)
      DispatchQueue.main.async { finish(available) }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish(false) }
  }
}

/// The system owns persistent history, including the user's recent-items limit.
extension NativeApp: NSMenuDelegate {
  func installRecentMenu(in file: NSMenu) {
    let title = NativeLanguage.current == "en" ? "Open Recent" : "打开最近使用的文档"
    let parent = file.insertItem(withTitle: title, action: nil, keyEquivalent: "", at: 2)
    let submenu = NSMenu(title: title)
    submenu.delegate = self
    submenu.autoenablesItems = false
    parent.submenu = submenu
  }

  func noteRecentDocument(_ session: Session) {
    guard !NativeRuntime.checking, !NativeRuntime.safeMode, !session.isUntitled else { return }
    let url = session.store.url.standardizedFileURL
    guard canListRecentDocument(url) else { return }
    NSDocumentController.shared.noteNewRecentDocumentURL(url)
  }

  private func canListRecentDocument(_ url: URL) -> Bool {
    guard url.isFileURL,
      !url.pathComponents.contains(where: { [WorkspaceFiles.trash, ".Trash", ".Trashes", ".."].contains($0) }),
      ["kangaroo", "textbundle"].contains(url.pathExtension.lowercased())
        || LegacyImport.markdownExtensions.contains(url.pathExtension.lowercased())
    else { return false }
    if let root = draftRecoveryRoot, url.path.lowercased().hasPrefix(root.path.lowercased() + "/") {
      return false
    }
    return true
  }

  private var rawDocumentHistory: [URL] {
    guard !NativeRuntime.safeMode else { return [] }
    #if !KANGAROO_DISTRIBUTION
    if NativeRuntime.checking { return recentDocuments.fixtureURLs }
    #endif
    return NSDocumentController.shared.recentDocumentURLs
  }

  private func listedDocuments(_ urls: [URL]) -> [URL] {
    // Do not query Finder icons, aliases or file attributes while displaying
    // history. A drive may be disconnected or the file may live in the cloud.
    var seen = Set<String>()
    return urls.filter { canListRecentDocument($0) && seen.insert($0.path).inserted }
  }

  var recentDocumentURLs: [URL] { listedDocuments(rawDocumentHistory) }

  func menuNeedsUpdate(_ menu: NSMenu) {
    populateRecents(menu, urls: rawDocumentHistory)
  }

  func populateRecents(_ menu: NSMenu, urls: [URL]) {
    menu.removeAllItems()
    let english = NativeLanguage.current == "en"
    let files = listedDocuments(urls)
    let grouped = Dictionary(grouping: files) { $0.lastPathComponent.lowercased() }
    for url in files {
      let short = url.lastPathComponent
      let title = grouped[short.lowercased()]?.count == 1 ? short : (url.path as NSString).abbreviatingWithTildeInPath
      let item = menu.addItem(withTitle: title, action: #selector(openRecentDocument(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = url
      item.toolTip = url.path
    }
    if files.isEmpty {
      menu.addItem(withTitle: english ? "No Recent Documents" : "没有最近使用的文档",
        action: nil, keyEquivalent: "").isEnabled = false
    }
    menu.addItem(.separator())
    let clear = menu.addItem(withTitle: english ? "Clear Menu" : "清除菜单",
      action: #selector(clearDocumentHistory), keyEquivalent: "")
    clear.target = self
    clear.isEnabled = !urls.isEmpty || !recentlyClosedTabs.isEmpty
  }

  @objc private func openRecentDocument(_ item: NSMenuItem) {
    if let url = item.representedObject as? URL { openRecentDocument(at: url) }
  }

  func openRecentDocument(at url: URL) {
    guard canListRecentDocument(url) else { return }
    let host = revealAppWindow()
    if host !== self { host.openRecentDocument(at: url); return }
    recentDocuments.cancel()
    if let existing = sessions.first(where: { !$0.isUntitled && $0.store.url.path == url.path }) {
      calendarWorkspace?.close()
      activateSession(existing)
      noteRecentDocument(existing)
      return
    }
    let originalTab = current?.tabID
    let originalRevision = current?.searchRevision
    let originalWelcome = editorWelcome.map(ObjectIdentifier.init)
    let originalCalendar = calendarWorkspace.map(ObjectIdentifier.init)
    editorWelcome?.checking(url)
    recentDocuments.check(url) { [weak self] available in
      guard let self else { return }
      self.editorWelcome?.checking(nil)
      guard !self.rendererClosed, self.window.isVisible, !self.window.isMiniaturized, self.window.attachedSheet == nil,
        !self.terminationApproved, !self.terminationRequestPending, !self.windowCloseRequestPending,
        self.current?.tabID == originalTab, self.current?.searchRevision == originalRevision,
        (self.window.firstResponder as? NSTextView)?.hasMarkedText() != true,
        self.editorWelcome.map(ObjectIdentifier.init) == originalWelcome,
        self.calendarWorkspace.map(ObjectIdentifier.init) == originalCalendar else { return }
      if available {
        self.open(url)
      } else if self.editorWelcome?.showUnavailable(url) != true {
        let english = NativeLanguage.current == "en"
        let name = url.lastPathComponent
        let message = english
          ? "“\(name)” is unavailable. Reconnect the drive or use ⌘O to find the file."
          : "暂时无法访问“\(name)”。请连接磁盘，或按 ⌘O 重新选择文件。"
        if self.status.superview?.isHidden == true {
          self.updateDocumentStatus(message)
        } else if !NativeRuntime.checking {
          // Preserve a save error or recovery warning already shown in the footer.
          let alert = NSAlert()
          alert.messageText = message
          alert.informativeText = url.path
          alert.beginSheetModal(for: self.window)
        }
      }
    }
  }

  @objc func requestClearDocumentHistory() {
    recentDocuments.cancel()
    editorWelcome?.checking(nil)
    #if !KANGAROO_DISTRIBUTION
    if NativeRuntime.checking {
      if recentDocuments.confirmClear?() == true { clearDocumentHistory() }
      return
    }
    #endif
    let english = NativeLanguage.current == "en"
    let alert = NSAlert()
    alert.messageText = english ? "Clear document history?" : "清除文档记录？"
    alert.informativeText = english
      ? "This clears recent documents and closed tabs. Your files and pinned tabs will stay in place."
      : "这会清除最近打开的文档和已关闭标签页的记录。文件和固定标签页都会保留。"
    alert.addButton(withTitle: NativeLanguage.text("取消")).keyEquivalent = "\u{1b}"
    alert.addButton(withTitle: english ? "Clear History" : "清除记录").hasDestructiveAction = true
    alert.beginSheetModal(for: window) { [weak self] result in
      if result == .alertSecondButtonReturn { self?.clearDocumentHistory() }
    }
  }

  @objc func clearDocumentHistory() {
    recentDocuments.cancel()
    recentlyClosedTabs.removeAll()
    #if !KANGAROO_DISTRIBUTION
    if NativeRuntime.checking { recentDocuments.fixtureURLs.removeAll() }
    #endif
    if !NativeRuntime.checking && !NativeRuntime.safeMode { NSDocumentController.shared.clearRecentDocuments(nil) }
    editorWelcome?.refreshHistory()
  }
}
