import AppKit
import KangarooCore

extension NativeApp {
  func navigationRailChecks() throws {
    guard let source = current?.store.url else { throw BundleFailure("Navigation rail requires a document") }
    // No queued mouse-up. Stay in tracking mode through a stationary hold,
    // then return without a click once the physical button has been released.
    var polls = 0
    let started = ProcessInfo.processInfo.systemUptime
    let cancelled = self.window.nextLeftDragEvent {
      polls += 1
      return polls < 3
    }
    guard cancelled == nil, polls == 3, ProcessInfo.processInfo.systemUptime - started < 3
    else { throw BundleFailure("Lost mouse-up did not end a stationary drag safely") }
    print("PASS mouse tracking: stationary hold and interrupted release without clicks.")
    let suite = "KangarooNavigationRail." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("测试.kangaroo", isDirectory: true)
    try FileManager.default.copyItem(at: source, to: file)
    let host = NativeApp()
    host.todoPreferences = defaults
    host.deliverCalendarReminder = { _ in }
    host.buildWindow()
    let window = host.window!
    window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
    host.setWorkspaceRoot(root)
    host.open(file)
    defer { host.calendarWorkspace?.close(); host.stopCalendarReminders(); host.stopPomodoroTicker(); window.orderOut(nil) }
    guard let folder = host.workspacePaneButton, let search = host.workspaceSearchButton,
      let calendar = host.calendarButton, let format = host.formatPaneButton, let settings = host.settingsButton, let collapse = host.navigationCollapseButton,
      let content = window.contentView else { throw BundleFailure("Missing left navigation buttons") }
    func check(_ condition: Bool, _ message: String) throws {
      if !condition { throw BundleFailure("Navigation rail: " + message) }
    }
    func layout() {
      content.layoutSubtreeIfNeeded(); host.documentSplit.layoutPanes(); content.layoutSubtreeIfNeeded()
    }
    func rect(_ view: NSView) -> NSRect {
      let r = view.convert(view.bounds, to: content)
      return NSRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height)
    }
    func key(_ type: NSEvent.EventType, _ code: UInt16, shift: Bool = false) throws {
      let characters = code == 48 ? (shift ? "\u{19}" : "\t") : code == 49 ? " " : "\r"
      guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: shift ? [.shift] : [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
      else { throw BundleFailure("Missing navigation key event") }
      window.sendEvent(event)
    }
    for size in [NSSize(width: 1200, height: 800), NSSize(width: 850, height: 550)] {
      window.setContentSize(size); layout()
      let width = size.width * 0.22 - 38
      try check(rect(host.workspacePane) == NSRect(x: 37, y: 40, width: width, height: size.height - 41), "directory dimensions at \(size)")
      for (button, y) in [(folder, 44.0), (search, 74.0), (calendar, 104.0), (format, size.height - 97), (settings, size.height - 67), (collapse, size.height - 37)] {
        try check(rect(button) == NSRect(x: 4.5, y: y, width: 28, height: 28), "button geometry: \(button.toolTip ?? "")")
      }
    }
    folder.performClick(nil); folder.performClick(nil)
    try check(host.navigationExpanded && folder.state == .on, "repeated directory click")
    window.makeFirstResponder(folder)
    let stops: [NSButton] = [search, calendar, format, settings, collapse] + host.workspaceHeaderButtons
    for target in stops {
      try key(.keyDown, 48)
      try check(window.firstResponder === target, "directory Tab to \(target.toolTip ?? "")")
    }
    try key(.keyDown, 48)
    try check(window.firstResponder is NSTextView, "directory actions to editor")
    try key(.keyDown, 48, shift: true)
    try check(window.firstResponder === host.workspaceHeaderButtons.last, "editor to last directory action")
    search.performClick(nil)
    try check(host.workspaceHeaderView?.isHidden == true, "directory header gives its space to search")
    try key(.keyDown, 48)
    try check(window.firstResponder === host.searchSidebar.scope, "search field to search scope")
    try key(.keyDown, 48)
    try check(window.firstResponder === host.focused, "scope to editor")
    try key(.keyDown, 48, shift: true)
    try check(window.firstResponder === host.searchSidebar.scope, "editor to scope")
    try key(.keyDown, 48, shift: true)
    try check(host.searchSidebar.input.currentEditor() === window.firstResponder, "scope back to search")
    host.searchSidebar.input.stringValue = "原版"
    try check(search.state == .on && search.toolTip == "显示目录", "search selects and changes its title")
    collapse.performClick(nil); layout()
    try check(!host.navigationExpanded && search.state == .on && rect(collapse).minX == 4, "collapsed search")
    folder.performClick(nil); search.performClick(nil)
    try check(!host.navigationExpanded && search.state == .on && host.searchSidebar.input.stringValue == "原版", "retained logical page and query")
    window.makeFirstResponder(collapse); try key(.keyDown, 48)
    try check(window.firstResponder is NSTextView, "collapsed rail to editor")
    calendar.performClick(nil); layout()
    try check(host.calendarWorkspace != nil && host.navigationExpanded && host.navigationWidth.constant == 36, "calendar from collapsed")
    window.makeFirstResponder(folder); try key(.keyDown, 48, shift: true)
    try check(window.firstResponder === host.detailToggleButton, "calendar reverse boundary")
    calendar.performClick(nil)
    try check(host.calendarWorkspace == nil && !host.navigationExpanded && search.state == .on, "calendar restores collapsed search")
    calendar.performClick(nil); folder.performClick(nil)
    try check(host.calendarWorkspace == nil && host.navigationExpanded && folder.state == .on, "directory exits calendar")
    window.makeFirstResponder(format); try key(.keyDown, 49)
    try check(host.formatScroll?.isHidden == false, "Space waits for release")
    try key(.keyUp, 49)
    try check(host.formatScroll?.isHidden == true && defaults.string(forKey: "codex.toolbar.visibility.v1") == "hidden", "Space release and stored toolbar")
    try key(.keyDown, 49); try key(.keyDown, 48); try key(.keyUp, 49)
    try check(host.formatScroll?.isHidden == true && host.navigationExpanded, "moving focus cancels Space")
    window.makeFirstResponder(format); try key(.keyDown, 36)
    try check(host.formatScroll?.isHidden == false, "Return activates immediately")
    defaults.set(#"{"editorWidth":" 132 ","previewWidth":30.77,"unknown":12}"#, forKey: "codex.layout.settings.v1")
    host.documentSplit.resizeWorkspace(atWindowX: content.bounds.width * 0.325)
    host.documentSplit.onWorkspaceResize?()
    guard let raw = defaults.string(forKey: "codex.layout.settings.v1"),
      let json = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: NSNumber]
    else { throw BundleFailure("Missing sidebar layout settings") }
    try check(Set(json.keys) == ["sidebarWidth", "editorWidth", "previewWidth"] && json["sidebarWidth"] == 32.5
      && json["editorWidth"] == 100 && json["previewWidth"] == 30.8, "normalizes all three layout widths")
    defaults.removeObject(forKey: "codex.layout.settings.v1")
    host.documentSplit.onWorkspaceResize?()
    let baseline = defaults.string(forKey: "codex.layout.settings.v1") ?? ""
    let saved = try JSONSerialization.jsonObject(with: Data(baseline.utf8)) as? [String: Double]
    try check(saved == ["sidebarWidth": 32.5, "editorWidth": 94, "previewWidth": 46], "default layout widths")
    window.setContentSize(.init(width: 1200, height: 800))
    host.documentSplit.resizeWorkspace(atWindowX: 264)
    layout()
    let split = host.documentSplit
    func hit(_ x: CGFloat, fromTop y: CGFloat) -> NSView? {
      content.hitTest(NSPoint(x: x, y: content.bounds.height - y))
    }
    try check(hit(258, fromTop: 200) === split && hit(269.5, fromTop: 200) === split
      && hit(257, fromTop: 200) !== split && hit(271, fromTop: 200) !== split,
      "12pt divider starts at x258")
    try check(hit(264, fromTop: 39) !== split && hit(264, fromTop: 40.5) === split,
      "divider starts at the top of the left sidebar")
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
      NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 400), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    window.postEvent(mouse(.leftMouseUp, 447), atStart: true)
    window.postEvent(mouse(.leftMouseDragged, 447), atStart: true)
    split.mouseDown(with: mouse(.leftMouseDown, 269.5))
    try check(split.workspacePercent == 37.3, "dragging from the outer edge updates the sidebar")
    print("PASS native left navigation: button geometry, directory actions, search, calendar restore, keys and stored layout.")
  }
}
