import AppKit
import KangarooCore

extension NativeApp {
  // This check runs in its own app process, with independent preferences and a silent clock.
  func pomodoroChecks() throws {
    let suite = "KangarooTimerChecks." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    var date = Date(timeIntervalSince1970: 1_796_299_200)
    todoPreferences = defaults
    dateTodoClock = { date }
    pomodoro = PomodoroTimer(defaults, clock: { date })
    var overlays: [PomodoroPhase] = []
    var chimes = 0
    pomodoroOverlayOverride = { overlays.append($0) }
    pomodoroChimeOverride = { chimes += 1 }
    defer {
      stopPomodoroTicker()
      defaults.removePersistentDomain(forName: suite)
    }
    func require(_ condition: Bool, _ message: String) throws {
      if !condition { throw BundleFailure("Pomodoro: " + message) }
    }
    func descendants(_ root: NSView) -> [NSView] {
      root.subviews.flatMap { [$0] + descendants($0) }
    }
    func button(_ name: String) throws -> NSButton {
      let controls = descendants(pomodoroPane).compactMap { $0 as? NSButton }
      guard let b = controls.first(where: { $0.accessibilityLabel() == name || $0.title == name })
      else {
        throw BundleFailure("Pomodoro control missing: " + name)
      }
      return b
    }
    pomodoroPaneButton?.performClick(nil)
    try require(
      visibleDetailPanel == .pomodoro && pomodoroTicker != nil, "stopwatch opens a live panel")
    func press(_ key: UInt16, _ text: String, _ type: NSEvent.EventType = .keyDown) throws {
      guard
        let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: text,
          charactersIgnoringModifiers: text, isARepeat: false, keyCode: key)
      else { throw BundleFailure("Missing test key") }
      NSApp.sendEvent(event)
    }
    if let upstream = enabledFormatButtons.last {
      window.makeFirstResponder(upstream)
      try press(48, "\t")
      try require(
        window.firstResponder === button("专注"), "Tab enters the mode strip from the editor toolbar")
      try press(48, "\t")
      try press(49, " ")
      try require(pomodoro.activeMode == .focus, "Space arms the mode button")
      try press(49, " ", .keyUp)
      try require(pomodoro.activeMode == .shortBreak, "Space release selects the mode")
      let active = try button("短休息")
      try require(window.firstResponder === active && (active.accessibilityValue() as? NSNumber)?.intValue == 1,
        "choosing a mode preserves keyboard focus and exposes the active mode")
      try press(48, "\t")
      let following = try button("长休息")
      try require(window.firstResponder === following, "Tab continues to the next mode after selection")
    }
    try button("长休息").performClick(nil)
    try require(pomodoro.readout == "15:00", "long break preview")
    try mediaScreenshot(pomodoroPane, path: "/private/tmp/kangaroo-native-pomodoro.png")
    try button("自定义").performClick(nil)
    try mediaScreenshot(pomodoroPane, path: "/private/tmp/kangaroo-native-pomodoro-custom.png")
    let language = NativeLanguage.current
    for locale in ["zh", "en"] {
      NativeLanguage.current = locale
      let narrow = PomodoroPane(self)
      narrow.frame = .init(x: 0, y: 0, width: 235, height: 850)
      narrow.layoutSubtreeIfNeeded()
      let labels = descendants(narrow).compactMap { $0 as? NSTextField }
      for field in labels where !field.isHiddenOrHasHiddenAncestor &&
        (field.stringValue.contains("分钟") || field.stringValue.hasSuffix(" min") ||
          field.stringValue.hasSuffix("时间") || field.stringValue.hasSuffix(" time") ||
          field.stringValue.contains("Today’s") || field.stringValue.hasPrefix("今日第")) {
        try require(field.frame.width >= field.intrinsicContentSize.width &&
          field.frame.maxX <= (field.superview?.bounds.maxX ?? 0), "narrow duration: " + field.stringValue)
      }
    }
    NativeLanguage.current = "en"
    pomodoroPane.refresh()
    let controls = descendants(pomodoroPane).compactMap { $0 as? NSButton }
    let names = controls.compactMap { $0.accessibilityLabel() }
    try require(names.contains("Previous month") && names.contains("Next month"),
      "English calendar navigation labels")
    try mediaScreenshot(pomodoroPane, path: "/private/tmp/kangaroo-native-pomodoro-en.png")
    NativeLanguage.current = language
    pomodoroPane.refresh()
    let sliders = descendants(pomodoroPane).compactMap { $0 as? NSSlider }
    try require(sliders.count == 2, "both duration controls")
    let work = sliders[0]
    window.contentView?.layoutSubtreeIfNeeded()
    try require(window.makeFirstResponder(work), "focus duration slider")
    try press(124, "\u{f703}")
    try press(124, "\u{f703}")
    try require(window.firstResponder === work && pomodoro.workMinutes == 27,
      "consecutive arrow steps retain duration focus")
    try press(123, "\u{f702}")
    try press(123, "\u{f702}")
    try require(pomodoro.workMinutes == 25, "arrow steps restore duration")
    let originalSize = work.frame.size
    work.setFrameSize(NSSize(width: 80.5, height: 20))
    func pointer(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
      let point = work.convert(NSPoint(x: x, y: work.bounds.midY), to: nil)
      guard
        let event = NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
          pressure: 1)
      else { throw BundleFailure("Missing slider event") }
      return event
    }
    work.mouseDown(with: try pointer(.leftMouseDown, x: 40))
    work.mouseUp(with: try pointer(.leftMouseUp, x: 40))
    try require(pomodoro.workMinutes == 25, "clicking inside the thumb preserves its value")
    work.mouseDown(with: try pointer(.leftMouseDown, x: 21))
    try require(
      pomodoro.workMinutes == 13 && PomodoroTimer(defaults).workMinutes == 25,
      "track preview before release")
    work.mouseDragged(with: try pointer(.leftMouseDragged, x: 60))
    try require(pomodoro.workMinutes == 50, "drag tracking")
    work.mouseDragged(with: try pointer(.leftMouseDragged, x: 10))
    work.mouseUp(with: try pointer(.leftMouseUp, x: 10))
    work.setFrameSize(originalSize)
    try require(
      pomodoro.workMinutes == 2 && PomodoroTimer(defaults).workMinutes == 2, "duration persistence")
    try button("开始或暂停").performClick(nil)
    date.addTimeInterval(30)
    try button("暂停").performClick(nil)
    try require(pomodoro.phase == .paused && pomodoro.readout == "01:30", "paused remainder")
    try button("开始或暂停").performClick(nil)
    toggleLastDetail()
    try require(
      visibleDetailPanel == nil && lastDetailPanel == .pomodoro, "hide panel while running")
    date.addTimeInterval(90)
    pomodoroTicker?.fire()
    pomodoroTicker?.fire()
    try require(
      chimes == 1 && overlays == [.workComplete] && pomodoro.history.count == 1,
      "one hidden completion")
    toggleLastDetail()
    try require(visibleDetailPanel == .pomodoro && pomodoro.cycle == 1, "reopen completion")
    try button("开始或暂停").performClick(nil)
    try require(
      overlays == [.workComplete, .rest] && pomodoro.phase == .rest, "start break from completion")
    toggleAttachmentPane()
    try require(visibleDetailPanel == .attachment, "switch to attachments")
    togglePomodoroPane()
    try require(
      visibleDetailPanel == .pomodoro && pomodoro.phase == .rest, "return to active break")
    try button("跳过").performClick(nil)
    try require(chimes == 2 && overlays.last == .breakComplete, "finish break")
    let restored = PomodoroTimer(defaults)
    try require(
      restored.phase == .breakComplete && restored.history.count == 1 && restored.workMinutes == 2,
      "restore")
    defaults.set(#"{"phase":"work-paused","workMinutes":17}"#, forKey: PomodoroTimer.stateKey)
    let legacy = PomodoroTimer(defaults, clock: { date })
    legacy.durations(work: 13, rest: 5, commit: true)
    try require(legacy.remaining == 780_000, "editing a legacy paused duration with no remainder")
    print(
      "PASS native Pomodoro: sidebar, modes, sliders, pause, hidden completion, break, history and restoration."
    )
  }
}
