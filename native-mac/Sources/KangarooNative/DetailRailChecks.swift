import AppKit
import KangarooCore

extension NativeApp {
  func detailRailChecks() throws {
    guard let rail = rightRail, let first = enabledFormatButtons.last,
      let todo = todoPaneButton as? SidebarRailButton,
      let timer = pomodoroPaneButton as? SidebarRailButton
    else { throw BundleFailure("Detail rail controls missing") }
    let previous = todoPreferences
    let suite = "KangarooRailChecks." + UUID().uuidString
    todoPreferences = UserDefaults(suiteName: suite)!
    defer {
      todoPreferences.removePersistentDomain(forName: suite)
      todoPreferences = previous
    }
    func require(_ truth: Bool, _ text: String) throws {
      if !truth { throw BundleFailure("Detail rail: " + text) }
    }
    func order() -> [SidebarRailItem] { rail.buttons.compactMap(\.panel) }
    rail.restoreOrder()
    try require(order() == [.todo, .attachment, .pomodoro], "default")
    func checkFocusRings(_ view: NSView) throws {
      if let button = view as? ThemedButton {
        try require(button.focusRingType == .none, "system focus ring on \(button.toolTip ?? button.title)")
      }
      for child in view.subviews { try checkFocusRings(child) }
    }
    func click(_ button: SidebarRailButton) throws {
      window.contentView?.layoutSubtreeIfNeeded()
      let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
      func event(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: center, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
      }
      window.postEvent(event(.leftMouseUp), atStart: true)
      window.sendEvent(event(.leftMouseDown))
    }
    for button in rail.buttons {
      try click(button)
      try require(window.firstResponder === button && button.state == .on, "mouse selects panel")
      try checkFocusRings(window.contentView!)
      if button === todo {
        try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-rail-click.png")
      }
      try require(!button.showsKeyboardFocus && !button.isHighlighted, "no focus or press outline after click")
      try click(button)
      try require(visibleDetailPanel == nil && button.state == .off && !button.showsKeyboardFocus,
        "repeat click closes panel without a focus outline")
    }
    try require(
      rail.move(timer, to: todo, after: false) && visibleDetailPanel == nil, "move without opening")
    try require(order() == [.pomodoro, .todo, .attachment], "move to first")
    let stored = todoPreferences.string(forKey: SidebarRail.detailOrderKey)
    try require(stored == #"["pomodoro","todo","attachment"]"#, "serialized order")
    window.makeFirstResponder(first)
    guard
      let tab = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\t",
        charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)
    else { throw BundleFailure("Tab event unavailable") }
    // Dequeue Tab just like the preceding mouse-up so AppKit updates currentEvent.
    window.postEvent(tab, atStart: true)
    guard let key = window.nextEvent(matching: .keyDown, until: .distantPast, inMode: .default, dequeue: true)
    else { throw BundleFailure("Unable to dispatch Tab") }
    window.sendEvent(key)
    try require(window.firstResponder === timer && timer.showsKeyboardFocus, "Tab shows focus in rearranged order")
    timer.isHidden = true
    timer.isEnabled = false
    window.makeFirstResponder(first)
    window.sendEvent(tab)
    try require(window.firstResponder === todo, "a hidden first button is skipped after reordering")
    timer.isEnabled = true
    timer.isHidden = false
    window.makeFirstResponder(timer)
    try click(timer)
    try require(!timer.showsKeyboardFocus && timer.state == .on, "mouse clears existing keyboard outline")
    try click(timer)
    try require(!rail.move(timer, to: timer, after: false), "same button")
    todoPreferences.set(
      #"[" attachment ",null,"attachment","unknown"]"#, forKey: SidebarRail.detailOrderKey)
    rail.restoreOrder()
    try require(order() == [.attachment, .todo, .pomodoro], "normalize existing settings")
    todoPreferences.set("invalid", forKey: SidebarRail.detailOrderKey)
    rail.restoreOrder()
    try require(order() == [.todo, .attachment, .pomodoro], "invalid JSON")
    todoPreferences.set(stored, forKey: SidebarRail.detailOrderKey)
    rail.restoreOrder()
    try require(order() == [.pomodoro, .todo, .attachment], "restore saved order")
    guard let navigation = navigationRail,
      let workspace = workspacePaneButton as? SidebarRailButton,
      let search = workspaceSearchButton as? SidebarRailButton, let calendar = calendarButton
    else {
      throw BundleFailure("Missing navigation buttons")
    }
    try require(
      !rail.move(search, to: timer, after: true), "cross-rail drop leaves both orders intact")
    try require(navigation.move(search, to: workspace, after: false), "move search")
    try require(
      navigation.arrangedSubviews == [search, calendar, workspace], "calendar follows search")
    try require(
      todoPreferences.string(forKey: SidebarRail.detailOrderKey) == stored,
      "independent rail preferences")
    print(
      "PASS native sidebar rails: mouse and keyboard focus, moves, persistence, recovery and calendar placement."
    )
  }
}
