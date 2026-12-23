import AppKit
import KangarooCore

extension NativeApp {
  func welcomeRecentsChecks() throws {
    guard NativeRuntime.checking else { throw BundleFailure("An isolated fixture is required") }
    let suite = "KangarooWelcome." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
    let savedLanguage = NativeLanguage.current, theme = NativeTheme.current, appearance = NSApp.appearance
    let host = NativeApp()
    host.todoPreferences = defaults
    host.outlinePreferences = defaults
    host.trashPreferences = defaults
    host.tabPreferences = defaults
    host.themeDefaults = defaults
    host.draftRecoveryRoot = root.appendingPathComponent("Drafts", isDirectory: true)
    defer {
      host.recentDocuments.cancel()
      host.window?.orderOut(nil)
      host.stopCalendarReminders()
      host.stopPomodoroTicker()
      host.sessions.forEach { $0.releaseEditorResources() }
      defaults.removePersistentDomain(forName: suite)
      try? fm.removeItem(at: root)
      NativeLanguage.current = savedLanguage
      NativeTheme.current = theme
      NSApp.appearance = appearance
      window.makeKeyAndOrderFront(nil)
    }
    func check(_ condition: @autoclosure () -> Bool, _ step: String) throws {
      guard condition() else { throw BundleFailure("Welcome recents: " + step) }
    }
    func wait(_ step: String, _ condition: () -> Bool) throws {
      let limit = ProcessInfo.processInfo.systemUptime + 6
      while !condition(), ProcessInfo.processInfo.systemUptime < limit {
        RunLoop.current.run(until: Date().addingTimeInterval(0.025))
      }
      try check(condition(), step)
    }
    func key(_ code: UInt16, shift: Bool = false) throws {
      guard let control = host.window.firstResponder as? NSButton,
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.window.windowNumber, context: nil,
          characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
      else { throw BundleFailure("Welcome key event") }
      control.keyDown(with: event)
    }
    func layout() throws -> EditorWelcome {
      host.window.contentView?.layoutSubtreeIfNeeded()
      guard let page = host.editorWelcome else { throw BundleFailure("Missing welcome page") }
      page.layoutSubtreeIfNeeded()
      return page
    }
    func screenshot(_ name: String) throws {
      try mediaScreenshot(try layout(), path: "/private/tmp/kangaroo-native-welcome-" + name + ".png")
    }
    func note(_ name: String) throws -> URL {
      let file = root.appendingPathComponent(name, isDirectory: false)
      try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("# My notes 🦘\n".utf8).write(to: file)
      return file
    }

    let one = try note("设计/周报/项目进展.md")
    let two = try note("产品/周报/项目进展.md")
    let saved = try BundleStore.create(at: root.appendingPathComponent("读书笔记/海边的卡夫卡.kangaroo")).url
    let missing = root.appendingPathComponent("Archive/Research notes.md", isDirectory: false)
    let long = try note("Travel/A very long title — planning a trip along the coast with friends 🦘.markdown")
    let extra = try note("Travel/More.md")
    let fixtures = [one, two, saved, missing, long, extra]
    host.recentDocuments.fixtureURLs = [one, root.appendingPathComponent("回收站/Private.md"),
      root.appendingPathComponent(".Trashes/501/Private.md"), root.appendingPathComponent("Drafts/Hidden.md"),
      root.appendingPathComponent("drafts/Hidden.md"), root.appendingPathComponent("book.pdf")] + fixtures
    try check(host.recentDocumentURLs == fixtures, "filter private locations, deduplicate and retain full history")
    NativeLanguage.current = "zh"
    NativeTheme.current = ThemePalette.named("light-snow")
    NSApp.appearance = NSAppearance(named: .aqua)
    host.buildWindow()
    host.window.makeKeyAndOrderFront(nil)
    host.window.setContentSize(.init(width: 1200, height: 800))
    let welcome = try layout()
    let rows = welcome.recentRows
    try check(host.sessions.isEmpty && rows.count == 5 && rows.allSatisfy { $0.status == .ready },
      "display history without opening or probing any file")
    try check(welcome.historyHeading.stringValue == "最近打开" && !welcome.clearHistory.isHidden
      && welcome.firstUseHint.isHidden && welcome.focusStops.count == 9, "Chinese history layout")
    try check(rows[0].item?.folder == "设计 / 周报" && rows[1].item?.folder == "产品 / 周报"
      && rows[0].accessibilityLabel() != rows[1].accessibilityLabel()
      && rows[4].toolTip == long.path && rows[0].accessibilityHelp()?.contains(one.path) == true,
      "same names, tooltips and VoiceOver")
    try check(rows.last!.frame.maxY <= welcome.bounds.maxY && !welcome.historyHeading.frame.intersects(welcome.clearHistory.frame),
      "wide history fits")
    try screenshot("recent-zh")
    host.window.makeFirstResponder(welcome.folder)
    try key(48)
    try check(host.window.firstResponder === rows[0], "Tab enters recents")
    try key(125)
    try check(host.window.firstResponder === rows[1], "arrow navigation")
    try key(48, shift: true)
    try check(host.window.firstResponder === rows[0], "backtab")
    host.openRecentDocument(at: one)
    try key(53)
    try check(host.window.firstResponder === welcome.create && host.recentDocuments.pendingURL == nil &&
      rows[0].status == .ready, "Escape cancels the pending open and returns to New Document")
    NativeLanguage.current = "en"
    host.typography.uiFontSize = 18
    host.reloadWorkspaceTree()
    host.refreshLanguage()
    host.applyTheme("dark-ocean", persist: false)
    host.window.setContentSize(.init(width: 850, height: 500))
    host.toggleDetailPanel(.todo)
    let narrow = try layout()
    try wait("short window scrolls to fit every row") {
      host.window.contentView?.layoutSubtreeIfNeeded()
      return (narrow.recentRows.last?.frame.maxY ?? .infinity) <= narrow.bounds.maxY
    }
    try check(narrow.document.frame.maxY < narrow.folder.frame.minY &&
      !narrow.heading.frame.intersects(narrow.create.frame) && !narrow.historyHeading.frame.intersects(narrow.clearHistory.frame)
      && narrow.historyHeading.stringValue == "Recent Documents" && narrow.clearHistory.title == "Clear History…"
      && host.workspaceHeading.stringValue == "Workspace" && narrow.recentRows[1].visibleRect.height >= 59,
      "large English controls, narrow and short window")
    try screenshot("recent-en-dark")
    host.window.makeFirstResponder(narrow.folder)
    try key(119)
    try check(host.window.firstResponder === narrow.recentRows.last && narrow.recentRows.last!.visibleRect.height > 40,
      "End reveals the last row")
    try key(126)
    let offline = narrow.recentRows[3]
    try key(36)
    try wait("missing file") { offline.status == .unavailable }
    try check(host.current == nil && offline.accessibilityHelp()?.contains("⌘O") == true
      && host.recentDocumentURLs == fixtures, "missing file offers a retry without pruning the record")
    try screenshot("recent-unavailable")
    host.recentlyClosedTabs = [one]
    host.recentDocuments.confirmClear = { false }
    narrow.clearHistory.performClick(nil)
    try check(!host.recentlyClosedTabs.isEmpty && narrow.recentRows.count == 5, "cancel preserves history")
    host.recentDocuments.confirmClear = { true }
    // A check already in flight must not reopen a file after a privacy clear.
    host.openRecentDocument(at: one)
    host.requestClearDocumentHistory()
    RunLoop.current.run(until: Date().addingTimeInterval(0.12))
    _ = try layout()
    try check(host.current == nil && host.recentDocumentURLs.isEmpty && host.recentlyClosedTabs.isEmpty &&
      narrow.recentRows.isEmpty && narrow.clearHistory.isHidden && narrow.focusStops.count == 3 &&
      !narrow.firstUseHint.isHidden && narrow.firstUseHint.stringValue.contains("⌘S") &&
      narrow.firstUseHint.stringValue.contains("⌘P") && fm.fileExists(atPath: one.path), "privacy clear and first-use guidance")
    try screenshot("first-en-dark")
    host.recentDocuments.fixtureURLs = fixtures
    narrow.refreshHistory()
    _ = try layout()
    _ = try note("Archive/Research notes.md")
    host.window.makeFirstResponder(narrow.recentRows[3])
    try key(49)
    try wait("retry opened the reconnected document") { host.current?.store.url.path == missing.path }
    let data = try Data(contentsOf: missing)
    try check(host.editorWelcome == nil && host.sessions.count == 1 && data == Data("# My notes 🦘\n".utf8),
      "quick resume opened the selected file without editing it")
    host.openRecentDocument(at: one)
    host.current?.document = .object(["type": .string("doc"), "content": .array([.paragraph("继续写作")])])
    try wait("late file check") { host.recentDocuments.pendingURL == nil }
    try check(host.sessions.count == 1 && host.current?.store.url.path == missing.path &&
      host.current?.document.children.first?.children.first?["text"].string == "继续写作",
      "a slow open must not interrupt typing")
    print("PASS welcome recents, isolated history, private paths, narrow dark layout, keyboard, offline retry and clear.")
  }
}
