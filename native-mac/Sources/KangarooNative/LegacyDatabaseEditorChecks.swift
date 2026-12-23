import AppKit
import KangarooCore

extension NativeApp {
  func legacyDatabaseEditorChecks() throws {
    let env = ProcessInfo.processInfo.environment
    guard let workspacePath = env["KANGAROO_NATIVE_LEGACY_WORKSPACE"],
      let cachePath = env["KANGAROO_NATIVE_LEGACY_CACHE"]
    else {
      print(
        "SKIP legacy database window check: run compatibility-check.js --ui to supply its isolated fixture."
      )
      return
    }
    let root = URL(fileURLWithPath: workspacePath)
    let cache = URL(fileURLWithPath: cachePath)
    let bundle = root.appendingPathComponent("资料/旧数据库.kangaroo")
    let db = LegacyDatabase.cacheDatabase(for: root, cacheDirectory: cache)
    let databaseBefore = try Data(contentsOf: db)
    let projectionBefore = try Data(contentsOf: bundle.appendingPathComponent("text.md"))
    let record = try LegacyDatabase.read(bundle, workspaceRoot: root, cacheDirectory: cache)!
    let previous = sessions
    let previousIndex = activeIndex
    let previousWorkspace = workspace
    let previousCache = legacyDatabaseCacheDirectory
    defer {
      hideSearch()
      sessions = previous
      activeIndex = previousIndex
      workspace = previousWorkspace
      legacyDatabaseCacheDirectory = previousCache
      searchSidebar.input.stringValue = ""
      searchSidebar.results = []
      searchSidebar.table.reloadData()
      render()
    }
    func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
      guard try value() else { throw BundleFailure("Legacy database window: " + message) }
    }
    workspace = root
    legacyDatabaseCacheDirectory = cache
    showSearch()
    searchSidebar.workspaceScope = true
    searchSidebar.input.stringValue = "数据库专属内容"
    searchSidebar.schedule(immediate: true)
    let deadline = Date().addingTimeInterval(10)
    while searchSidebar.searching && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    try check(!searchSidebar.searching, "search completes")
    let result = searchSidebar.results.first { $0.url.path == bundle.path }
    try check(result != nil, "workspace search sees rich content absent from Markdown: " + searchSidebar.summary.stringValue + " results=" + searchSidebar.results.map { $0.url.path }.joined(separator: ","))
    try check(
      !FileManager.default.fileExists(atPath: bundle.appendingPathComponent("document.json").path),
      "search does not restore bundle")
    try check(try Data(contentsOf: db) == databaseBefore, "search does not change database")
    jumpToSearchResult(result!)
    try check(current?.store.url.path == bundle.path, "search opens the original bundle path")
    let session = current!
    try check(
      session.document == record.document, "complete rich JSON restored without Markdown roundtrip")
    try check(
      session.store.manifest["documentId"].string == "legacy-ui-document-id",
      "document identity restored")
    try check(
      session.store.recoveryNotice?.contains("旧数据库") == true, "restoration reported in status")
    try check(
      focused?.string.contains("数据库专属内容") == true && focused!.selectedRange().length > 0,
      "search result selection retained after restoration")
    try check(
      try Data(contentsOf: bundle.appendingPathComponent("text.md")) == projectionBefore,
      "opening preserves old projection")
    try check(
      mediaViews.contains { $0.node["attrs"]["id"].string == "legacy-stable-attachment" },
      "original attachment rendered")
    hideSearch()
    let paragraph = textViews.first { $0.nodePath == [1] }!
    restoreSelection(
      EditorSelection(path: [1], range: NSRange(location: paragraph.string.utf16.count, length: 0)))
    focused!.insertText("；原生编辑已保存", replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(session.dirty, "editing is enabled")
    session.undo.undo()
    try check(session.document == record.document, "undo preserves database structure")
    session.undo.redo()
    try session.store.save(session.document, assets: session.stagedAssets)
    refreshTitle()
    try check(
      try BundleStore(url: bundle).originalDocument == session.document,
      "saved restored document reopens")
    try check(
      session.document.children[2] == record.document.children[2],
      "task identity and calendar metadata remain intact")
    try check(
      try Data(contentsOf: db) == databaseBefore, "native edit/save never writes legacy database")
    try mediaScreenshot(
      window.contentView!, path: "/private/tmp/kangaroo-native-legacy-database.png")
    print(
      "PASS native legacy SQLite: readonly workspace search, cache discovery, in-place rich JSON restore, search selection, tasks/calendar, attachment, edit/undo/redo/save/reopen and unchanged database."
    )
  }
}
