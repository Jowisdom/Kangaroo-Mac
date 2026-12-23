import AppKit
import KangarooCore

extension NativeApp {
  func uiSmoke() {
    guard let session = current, !textViews.isEmpty else {
      print("FAIL no editable document")
      exit(1)
    }
    do {
      if CommandLine.arguments.contains(where: {
        [
          "--autosave-exit", "--autosave-window-close", "--autosave-save-then-exit",
          "--autosave-save-then-window-close", "--autosave-close-then-quit",
          "--autosave-save-close-then-quit",
        ].contains($0)
      }) {
        try automaticSaveExitCheck(
          closeWindow: CommandLine.arguments.contains(where: {
            $0.hasSuffix("window-close") || $0.contains("close-then-quit")
          }),
          saveFirst: CommandLine.arguments.contains(where: { $0.hasPrefix("--autosave-save-") }),
          quitAfterClose: CommandLine.arguments.contains(where: { $0.contains("close-then-quit") }))
        return
      }
      if CommandLine.arguments.contains("--bottom-return-only") { try bottomReturnChecks(); exit(0) }
      if CommandLine.arguments.contains("--editor-performance-only") { try editorPerformanceChecks(); exit(0) }
      if CommandLine.arguments.contains("--edit-viewport-only") { try editViewportChecks(); exit(0) }
      if CommandLine.arguments.contains("--large-document-only") { try largeDocumentChecks(); exit(0) }
      if CommandLine.arguments.contains("--clipboard-only") { try htmlClipboardChecks(); exit(0) }
      if CommandLine.arguments.contains("--search-only") { try searchEditorChecks(); exit(0) }
      if CommandLine.arguments.contains("--save-conflict-only") { try saveConflictChecks(); exit(0) }
      if CommandLine.arguments.contains("--search-cache-only") { try workspacePersistentSearchChecks(); exit(0) }
      if CommandLine.arguments.contains("--save-progress-only") { try saveProgressChecks(); exit(0) }
      if CommandLine.arguments.contains("--input-access-only") { try inputAccessChecks(); exit(0) }
      if CommandLine.arguments.contains("--find-only") { try documentFindChecks(); exit(0) }
      if CommandLine.arguments.contains("--quick-open-only") { try quickOpenChecks(); exit(0) }
      if CommandLine.arguments.contains("--writing-focus-only") { try writingFocusChecks(); exit(0) }
      if CommandLine.arguments.contains("--markdown-export-only") { try markdownExportChecks(); exit(0) }
      if CommandLine.arguments.contains("--welcome-recents-only") { try welcomeRecentsChecks(); exit(0) }
      if CommandLine.arguments.contains("--language-only") { try languageChecks(); exit(0) }
      if CommandLine.arguments.contains("--settings-only") { try settingsChecks(); exit(0) }
      if CommandLine.arguments.contains("--batch-import-only") { try batchImportChecks(); exit(0) }
      if CommandLine.arguments.contains("--editor-page-only") {
        try editorPageChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--navigation-rail-only") {
        try navigationRailChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--detail-layout-only") {
        try detailSidebarLayoutChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--detail-rail-only") {
        try detailRailChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--ordered-list-only") {
        try orderedListImportChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--pomodoro-only") {
        try pomodoroChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--document-navigation-only") {
        try documentNavigationChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--navigation-only") {
        try keyboardNavigationChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--table-tab-only") {
        try tableTabChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--table-structure-only") {
        try tableStructureChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--table-toolbar-only") {
        try tableToolbarChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--fullscreen-only") { try titlebarChecks(); testFullScreenTransition(); return }
      if CommandLine.arguments.contains("--titlebar-only") { try titlebarChecks(); exit(0) }
      if CommandLine.arguments.contains("--theme-only") { try themeChecks(); exit(0) }
      if CommandLine.arguments.contains("--blocks-only") { try blockEditorChecks(); exit(0) }
      if CommandLine.arguments.contains("--table-only") {
        try tableEditorChecks()
        try tableLayoutChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--pointer-only") {
        try pointerSelectionChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--selection-only") {
        try documentEditorChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--task-checkbox-only") {
        try taskCheckboxChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--toolbar-link-only") {
        try toolbarLinkChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--palette-only") {
        try colorPaletteChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--heading-menu-only") {
        try headingMenuChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--toolbar-layout-only") {
        try toolbarLayoutChecks()
        try toolbarKeyboardChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--date-only") {
        try dateInsertionChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--math-toolbar-only") {
        try mathToolbarChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--math-deletion-only") {
        try mathDeletionChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--math-editor-only") {
        try mathEditorChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--block-formula-only") {
        try blockFormulaChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--attachment-backfill-only") {
        try attachmentBackfillChecks(session)
        exit(0)
      }
      if CommandLine.arguments.contains("--workspace-tree-only") {
        try workspaceTreeChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--outline-only") {
        try outlineChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--editor-typing-only") {
        try editorTypingChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--chrome-mouse-only") {
        try chromeMouseChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--format-only") {
        try formatEditorChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--editor-polish-only") {
        try editorPolishChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--tab-performance-only") {
        try tabPerformanceChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--tabs-only") {
        try tabLifecycleChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--markdown-file-only") { try markdownFileChecks(); exit(0) }
      if CommandLine.arguments.contains("--markdown-editor-only") {
        try markdownEditorChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--calendar-workspace-only") {
        try calendarWorkspaceChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--inline-todo-date-only") {
        try inlineTodoDateChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--todo-schedule-only") {
        try todoScheduleChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--date-todos-only") {
        try dateTodoChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--document-todos-only") {
        try documentTodoChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--context-link-only") {
        try contextLinkChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--links-only") {
        try linkActionChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--media-cards-only") {
        try checkLocalMediaCards(session)
        exit(0)
      }
      if CommandLine.arguments.contains("--media-only") {
        try mediaEditorChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--promises-only") { try promisedFileChecks(); exit(0) }
      if CommandLine.arguments.contains("--assets-only") {
        try assetEditorChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--attachment-sync-only") {
        try attachmentSyncChecks(session)
        exit(0)
      }
      if CommandLine.arguments.contains("--attachment-sidebar-only") {
        try attachmentSidebarChecks()
        try attachmentCacheChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--trash-only") {
        try attachmentTrashEditorChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--rename-only") {
        try attachmentRenameEditorChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--directory-only") {
        try directoryEditorChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--export-only") {
        try exportChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--draft-recovery-seed") {
        try draftRecoveryChecks(seed: true)
        return
      }
      if CommandLine.arguments.contains("--draft-recovery-only") {
        try draftRecoveryChecks(seed: false)
        exit(0)
      }
      if CommandLine.arguments.contains("--untitled-only") {
        try untitledEditorChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--autosave-only") {
        try automaticSaveChecks()
        exit(0)
      }
      if CommandLine.arguments.contains("--help-and-recents-only") {
        try helpAndRecentsChecks()
        exit(0)
      }
      try helpAndRecentsChecks()
      try editorChecks()
      try markdownEditorChecks()
      try editorTypingChecks()
      try editorPolishChecks()
      try documentTodoChecks()
      try dateTodoChecks()
      try todoScheduleChecks()
      try inlineTodoDateChecks()
      try calendarWorkspaceChecks()
      try workspaceTreeChecks()
      try outlineChecks()
      try tableEditorChecks()
      try tableLayoutChecks()
      try tableToolbarChecks()
      try tableStructureChecks()
      try tableTabChecks()
      try tableClipboardChecks()
      try htmlClipboardChecks()
      try largeDocumentChecks()
      try mathEditorChecks()
      try blockFormulaChecks()
      try mathToolbarChecks()
      try dateInsertionChecks()
      try toolbarLayoutChecks()
      try toolbarKeyboardChecks()
      try headingMenuChecks()
      try toolbarLinkChecks()
      try colorPaletteChecks()
      try taskCheckboxChecks()
      try formatEditorChecks()
      try linkEditorChecks()
      try contextLinkChecks()
      try linkActionChecks()
      try blockEditorChecks()
      try saveAsEditorChecks()
      try batchImportChecks()
      try settingsChecks()
      try languageChecks()
      try importEditorChecks()
      try searchEditorChecks()
      try legacyDatabaseEditorChecks()
      try markdownFileChecks()
      try titlebarChecks()
      try themeChecks()
      try tabLifecycleChecks()
      try untitledEditorChecks()
      try automaticSaveChecks()
      try exportChecks()
      try keyboardNavigationChecks()
      try documentEditorChecks()
      try assetEditorChecks()
      try attachmentSidebarChecks()
      try directoryEditorChecks()
      try promisedFileChecks()
      try attachmentRenameEditorChecks()
      try attachmentTrashEditorChecks()
      try mediaEditorChecks()
    } catch {
      print("FAIL", error)
      exit(1)
    }
    guard let text = textViews.first else { exit(1) }
    let original = session.document
    for view in textViews {
      guard
        RichText.encode(
          view.attributedString(), blockType: session.document.node(at: view.nodePath).type)
          == session.document.node(at: view.nodePath).children
      else {
        print("FAIL rich text roundtrip", view.nodePath)
        exit(1)
      }
    }
    text.textStorage?.append(
      NSAttributedString(
        string: " 原生输入", attributes: text.attributes(for: .text(""))))
    textDidChange(Notification(name: NSText.didChangeNotification, object: text))
    guard session.dirty else {
      print("FAIL dirty tracking")
      exit(1)
    }
    session.undo.undo()
    guard session.document == original else {
      print("FAIL undo")
      exit(1)
    }
    session.undo.redo()
    do {
      try session.store.save(session.document)
      refreshTitle()
      guard try BundleStore(url: session.store.url).warning == nil else {
        throw BundleFailure("Saved hash mismatch")
      }
      window.contentView!.layoutSubtreeIfNeeded()
      let view = window.contentView!
      let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
      view.cacheDisplay(in: view.bounds, to: bitmap)
      try bitmap.representation(using: .png, properties: [:])!.write(
        to: URL(fileURLWithPath: "/private/tmp/kangaroo-native-editor.png"))
      print(
        "PASS native window, edit, undo/redo, save/reopen. Screenshot: /private/tmp/kangaroo-native-editor.png"
      )
      exit(0)
    } catch {
      print("FAIL", error)
      exit(1)
    }
  }
}

extension NativeApp {
  // This optional smoke test enters a separate macOS Space. Keep it out of the background suite.
  func testFullScreenTransition() {
    let session = current, document = current?.document
    var entered = false
    let deadline = Date().addingTimeInterval(15)
    guard let menu = NSApp.mainMenu?.items.first(where: { $0.identifier?.rawValue == "window-menu" })?.submenu,
      let index = menu.items.firstIndex(where: { $0.action == #selector(NSWindow.toggleFullScreen(_:)) })
    else { exit(1) }
    Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
      let title = menu.item(at: index)?.title
      let active = self.window.styleMask.contains(.fullScreen)
      if Date() > deadline {
        print("FAIL full screen transition, active \(active), entered \(entered), menu \(title ?? "-")")
        exit(1)
      }
      if !entered && active && title == "退出全屏" {
        entered = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { menu.performActionForItem(at: index) }
      } else if entered && !active && title == "进入全屏" {
        guard session === self.current, self.current?.document == document else { exit(1) }
        print("PASS native Window menu enters and exits full screen, active document retained.")
        exit(0)
      }
    }
    menu.performActionForItem(at: index)
  }

  func titlebarChecks() throws {
    guard let bar = editorTopBar, let add = newTabButton,
      let tab = tabs.arrangedSubviews.first as? ThemeTabButton,
      let zoom = window.standardWindowButton(.zoomButton) else { throw BundleFailure("Missing title controls") }
    window.contentView?.layoutSubtreeIfNeeded()
    func center(_ v: NSView) -> NSPoint {
      v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
    }
    for control in [add, tab, zoom] as [NSView] {
      if window.isTitleBackground(center(control)) { throw BundleFailure("Title gesture intercepted \(control)") }
    }
    let blank = bar.convert(NSPoint(x: bar.bounds.maxX - 12, y: bar.bounds.midY), to: nil)
    guard window.isTitleBackground(blank),
      window.isTitleBackground(NSPoint(x: blank.x, y: blank.y + 15)),
      !window.isTitleBackground(center(editorScroll)),
      let menu = NSApp.mainMenu?.items.first(where: { $0.identifier?.rawValue == "window-menu" })?.submenu,
      menu.items.contains(where: { $0.action == #selector(NSWindow.toggleFullScreen(_:))
        && $0.keyEquivalent == "f" && $0.keyEquivalentModifierMask == [.control, .command] })
    else { throw BundleFailure("Title strip bounds or full screen shortcut") }
    guard let visible = window.screen?.visibleFrame else { throw BundleFailure("Missing window screen") }
    let initial = window.frame, session = current, document = current?.document
    defer { window.setFrame(initial, display: true) }
    window.setFrame(visible.insetBy(dx: 64, dy: 48), display: true)
    let original = window.frame
    func doubleClick() throws {
      window.contentView?.layoutSubtreeIfNeeded()
      let location = bar.convert(NSPoint(x: bar.bounds.maxX - 12, y: bar.bounds.midY), to: nil)
      guard let event = NSEvent.mouseEvent(with: .leftMouseDown, location: location,
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 2, pressure: 1) else { throw BundleFailure("Missing zoom event") }
      window.sendEvent(event)
    }
    try doubleClick()
    guard !window.styleMask.contains(.fullScreen), window.frame == visible, window.frame != original
    else { throw BundleFailure("Expected desktop zoom to \(visible), got \(window.frame)") }
    try doubleClick()
    guard !window.styleMask.contains(.fullScreen), window.frame == original,
      session === current, current?.document == document
    else { throw BundleFailure("Expected restored frame \(original), got \(window.frame)") }
    print("PASS native titlebar: double click fills the desktop and restores the frame, controls and full screen shortcut retained.")
  }
}

extension LegacyPreferences {
  static func check(profile: URL) throws {
    let raw = try LegacyLocalStorage.read(profile.appendingPathComponent("Local Storage/leveldb"), keys: keys)
    let id = UUID().uuidString, defaults = UserDefaults(suiteName: id)!
    defer { defaults.removePersistentDomain(forName: id) }
    defaults.set("zh", forKey: NativeLanguage.key)
    for replace in [false, true] {
      defaults.set(["values":raw,"replace":replace], forKey: pending)
      try applyPending(defaults)
      guard defaults.string(forKey: NativeLanguage.key) == (replace ? "en" : "zh"),
        defaults.stringArray(forKey: NativeApp.pinnedTabsKey) == ["/tmp/中文.md"],
        defaults.string(forKey: NativeApp.workspacePreference) == "/tmp/测试📁",
        defaults.string(forKey: "todo.dateFilter") == "overdue", defaults.bool(forKey: "todo.hideCompleted"),
        raw["codex.theme.settings.v1"] == nil, defaults.object(forKey: pending) == nil
      else { throw BundleFailure("Legacy profile import failed") }
    }
    print("PASS legacy profile, language, workspace, pinned tabs, todo and preference conflict policies")
  }
}

enum NativeChecks {
  static func runCommands() {
    // Compatibility tests may invoke this mode. The shipped app has no JavaScript runtime.
    if CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--save-title-cases" {
      do {
        let cases = try JSONDecoder().decode(
          JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
        let titles = try cases.array.map { document -> JSONValue in
          let session = try Session.untitled()
          defer { session.removeUntitledBackingStore() }
          session.document = document
          return .string(session.suggestedSaveTitle)
        }
        try JSONValue.array(titles).encoded().write(to: URL(fileURLWithPath: CommandLine.arguments[3]))
        exit(0)
      } catch {
        print("FAIL", error)
        exit(1)
      }
    }
    if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--roundtrip" {
      do {
        let store = try BundleStore(url: URL(fileURLWithPath: CommandLine.arguments[2]))
        var doc = store.originalDocument
        var c = doc.children
        c.append(.paragraph("原生兼容性检查"))
        doc["content"] = .array(c)
        try store.save(doc)
        print("Native commit OK")
        exit(0)
      } catch {
        fputs("\(error)\n", stderr)
        exit(1)
      }
    }
    if NativeRuntime.checking { setbuf(stdout, nil) }
    if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--check-legacy-profile" {
      do { try LegacyPreferences.check(profile: URL(fileURLWithPath: CommandLine.arguments[2])); exit(0) }
      catch { print("FAIL", error); exit(1) }
    }
  }
}
