import AppKit
import KangarooCore

extension NativeApp {
  func quickOpenChecks() throws {
    guard NativeRuntime.checking else { throw BundleFailure("Quick Open tests need an isolated window") }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("Kangaroo-QuickOpen-" + UUID().uuidString)
    let fm = FileManager.default
    let previous = sessions, oldIndex = activeIndex, previousRoot = workspace
    let oldLanguage = NativeLanguage.current
    let originalDrafts = draftRecoveryRoot
    defer {
      quickOpenPanel?.cancelOperation(nil)
      recentDocuments.cancel()
      recentDocuments.fixtureURLs = []
      draftRecoveryRoot = originalDrafts
      sessions = previous
      activeIndex = oldIndex
      workspace = previousRoot
      NativeLanguage.current = oldLanguage
      buildMenu()
      render()
      try? fm.removeItem(at: root)
    }
    func check(_ value: @autoclosure () -> Bool, _ stage: String) throws {
      guard value() else { throw BundleFailure("Quick Open: " + stage) }
    }
    func wait(_ stage: String, _ done: () -> Bool) throws {
      let limit = ProcessInfo.processInfo.systemUptime + 6
      while !done(), ProcessInfo.processInfo.systemUptime < limit {
        RunLoop.current.run(until: Date().addingTimeInterval(0.03))
      }
      try check(done(), stage)
    }
    func make(_ name: String) throws -> URL {
      let file = root.appendingPathComponent(name)
      try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("# Hello 中文\n".utf8).write(to: file)
      return file
    }
    func panel() throws -> QuickOpenPanel {
      showQuickOpen()
      guard let opened = quickOpenPanel else { throw BundleFailure("Quick Open presentation") }
      try wait("sheet focus") { opened.isVisible && opened.input.currentEditor() != nil }
      return opened
    }
    func query(_ panel: QuickOpenPanel, _ value: String) {
      panel.input.stringValue = value
      panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.input))
    }
    func key(_ panel: QuickOpenPanel, _ code: UInt16) throws {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
      else { throw BundleFailure("Quick Open key fixture") }
      panel.sendEvent(event)
    }
    workspace = root
    draftRecoveryRoot = root.appendingPathComponent("Drafts")
    let store = try BundleStore.create(at: root.appendingPathComponent("工作/周会.kangaroo"))
    let first = Session(store)
    first.document = .object(["type": .string("doc"), "content": .array([.paragraph("正在编辑")])])
    let draft = try Session.untitled()
    defer { draft.removeUntitledBackingStore() }
    let one = try make("项目一/会议记录.md")
    let two = try make("项目二/会议记录.md")
    let other = try make("银行/重庆银行.md")
    let fresh = try make("项目三/概要🦘.markdown")
    _ = try make(".hidden/hidden.md")
    _ = try make("回收站/hidden.md")
    _ = try make("Drafts/hidden.md")
    _ = try make("Archive.textbundle/text.md")
    _ = try make("Archive.textbundle/attachments/secret.md")
    _ = try make("旧包/document.json")
    _ = try make("旧包/text.md")
    _ = try make("旧包/attachments/secret.md")
    let legacy = QuickOpenEntry.scan(root.appendingPathComponent("旧包"), excluding: [], privateRoot: nil,
      request: SearchRequest())
    try check(legacy.files.isEmpty, "old bundle as root")
    var many = (1...120).map { QuickOpenEntry(url: root.appendingPathComponent("notes/\($0).md"), recent: false) }
    many.append(QuickOpenEntry(url: root.appendingPathComponent("名单.md"), recent: false))
    let ranked = QuickOpenEntry.filter(many, query: "md", root: root, request: SearchRequest())
    try check(ranked.items.count == 80 && ranked.items.first?.title == "名单", "pinyin ahead of extension")
    recentDocuments.fixtureURLs = [one, one, store.url]
    sessions = [first,draft]
    activeIndex = 0
    render()
    restoreTabState()
    let snapshot = try BundleDestination.inspect(root)
    let alias = root.appendingPathComponent("alias.md")
    try fm.createSymbolicLink(at: alias, withDestinationURL: other)
    let firstPanel = try panel()
    try wait("initial scan") { !firstPanel.scanning }
    try mediaScreenshot(firstPanel.contentView!, path: "/private/tmp/kangaroo-native-quick-open.png")
    try check(firstPanel.results.count == 7 && firstPanel.results[0].tab == draft.tabID, "open tabs first, deduplication and private exclusions")
    try check(firstPanel.results.filter { $0.title == "会议记录" }.count == 2 &&
      firstPanel.results.contains { $0.url?.path == two.path }, "same names")
    try check(!firstPanel.results.contains { $0.url?.lastPathComponent == "text.md" }, "package boundaries")
    try wait("row layout") { firstPanel.table.rect(ofRow: 0).width > 320 }
    try key(firstPanel,125)
    try check(firstPanel.table.selectedRow == 1, "down arrow")
    try key(firstPanel,126)
    try check(firstPanel.table.selectedRow == 0, "up arrow")
    query(firstPanel, "chongqing")
    try wait("pinyin") { !firstPanel.filtering }
    try check(firstPanel.results.first?.url?.path == other.path, "pinyin lookup")
    query(firstPanel,"项目二/会议记录")
    try wait("path") { !firstPanel.filtering }
    try check(firstPanel.results.count == 1 && firstPanel.results[0].url?.path == two.path, "combine folder and name")
    query(firstPanel,"🦘")
    try key(firstPanel,53)
    try wait("cancel") { self.quickOpenPanel == nil }
    try check(current === first && first.dirty, "cancel preserved dirty editor")
    let second = try panel()
    try key(second,36)
    try wait("draft switch") { self.quickOpenPanel == nil && self.current === draft }
    NativeLanguage.current = "en"
    buildMenu()
    let third = try panel()
    query(third, "项目二")
    query(third, "🦘")
    try key(third,36)
    try wait("delayed return opens latest query") { self.current?.store.url.path == fresh.path }
    try check(sessions.count == 3 && first.dirty && first.document.children.first?.children.first?["text"].string == "正在编辑",
      "preserve unsaved data across tabs")
    guard try fm.destinationOfSymbolicLink(atPath: alias.path) == other.path else { throw BundleFailure("Alias changed") }
    try fm.removeItem(at: alias)
    var batches = [[QuickOpenEntry]]()
    let streamed = QuickOpenEntry.scan(root, excluding: [one.path, store.url.path], privateRoot: draftRecoveryRoot,
      request: SearchRequest(), batchInterval: 0) { batches.append($0) }
    try check(batches.count > 1 && batches.flatMap { $0 }.map(\.identity) == streamed.files.map(\.identity)
      && streamed.files.count == 4, "progressive batches, package and draft boundaries")
    let cancelled = SearchRequest()
    var batchCount = 0
    let stale = QuickOpenEntry.scan(root, excluding: [], privateRoot: draftRecoveryRoot,
      request: cancelled, batchInterval: 0) { _ in batchCount += 1; cancelled.cancel() }
    try check(batchCount == 1 && stale.files.isEmpty, "cancel in the middle of a slow scan")
    let unchanged = try BundleDestination.inspect(root)
    try check(snapshot == unchanged, "scan and open modified the workspace")
    let fourth = try panel()
    query(fourth, "nonexistent-zxz")
    try wait("no results") { !fourth.scanning && !fourth.filtering && fourth.results.isEmpty }
    try key(fourth,53)
    try wait("escape") { self.quickOpenPanel == nil }
    let offline = QuickOpenEntry.scan(root.appendingPathComponent("no-such-folder"), excluding: [], privateRoot: nil, request: SearchRequest())
    try check(offline.partial && offline.files.isEmpty, "missing volume")
    // Run the same single user journey across the new features. Unsaved
    // changes go to the exported copy, never back to the original Markdown.
    let inputBytes = try Data(contentsOf: fresh)
    guard let active = current, active.store.isMarkdownFile else { throw BundleFailure("Expected opened Markdown") }
    restoreSelection(.initial(in: active.document))
    toggleWritingFocus()
    try check(writingFocus != nil, "enter focus after switching documents")
    showDocumentReplace()
    documentFind.query.stringValue = "Hello"
    documentFind.replacement.stringValue = "旅行"
    documentFind.refreshQuery()
    try wait("find inside focus") { self.documentFind.hitCount == 1 && self.documentFind.replaceAll.isEnabled }
    documentFind.replaceAll.performClick(nil)
    try check(active.dirty && DocumentSearch.text(active.document).contains("旅行 中文"), "replace in Markdown")
    let exported = try writeExport(NativeExportSnapshot(active), format: .markdown, to: root)
    let reopened = try BundleStore.openMarkdown(exported)
    let sourceBytes = try Data(contentsOf: fresh)
    try check(DocumentSearch.text(reopened.originalDocument).contains("旅行 中文") && inputBytes == sourceBytes,
      "edited export opens independently without modifying source")
    documentFind.dismiss()
    active.undo.undo()
    endWritingFocus()
    try check(!active.dirty && DocumentSearch.text(active.document).contains("Hello 中文"), "undo after export")
    print("PASS Quick Open → Writing Focus → Replace All → export → reopen → undo with intact original Markdown.")
    print("PASS Quick Open: draft switching, pinyin, same names, paths, stale query, Return, Escape, offline directories, private content and untouched workspace.")
    if ProcessInfo.processInfo.environment["KANGAROO_QUICK_OPEN_STRESS"] == "1" {
      let folder = root.appendingPathComponent("Large")
      for group in 0..<120 {
        let dir = folder.appendingPathComponent("项目\(group)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for index in 0..<100 {
          try Data("# 不检索正文".utf8).write(to: dir.appendingPathComponent("会议记录-\(group)-\(index).md"))
        }
      }
      let start = ProcessInfo.processInfo.systemUptime
      var published = 0
      let large = QuickOpenEntry.scan(folder, excluding: [], privateRoot: nil, request: SearchRequest()) {
        published += $0.count
      }
      let scanned = ProcessInfo.processInfo.systemUptime
      let full = QuickOpenEntry.filter(large.files, query: "hyjl", root: folder, request: SearchRequest())
      let filtered = ProcessInfo.processInfo.systemUptime
      let exact = QuickOpenEntry.filter(large.files, query: "项目119/会议记录-119-99", root: folder, request: SearchRequest())
      try check(!large.partial && large.files.count == 12000 && full.count == 12000 && full.items.count == 80
        && exact.count == 1 && exact.items.first?.title == "会议记录-119-99", "large workspace matching")
      print("PASS Quick Open stress: 12000 files, \(published) streamed; scan \(scanned - start)s, pinyin \(filtered - scanned)s.")
    }
  }
}
