import AppKit
import KangarooCore

extension NativeApp {
  func languageChecks() throws {
    let suite = "KangarooLanguage." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let host = NativeApp()
    let original = NativeLanguage.current
    let theme = NativeTheme.current, appearance = NSApp.appearance
    let store = try BundleStore.create(at: root.appendingPathComponent("新建待办.kangaroo"))
    host.todoPreferences = defaults
    host.outlinePreferences = defaults
    host.trashPreferences = defaults
    host.tabPreferences = defaults
    host.automaticSavingEnabled = false
    host.buildWindow()
    let window = host.window!
    defer {
      host.formatPopover?.close()
      host.calendarWorkspace?.close()
      host.workspaceTodos.stop()
      host.stopCalendarReminders()
      host.stopPomodoroTicker()
      window.orderOut(nil)
      NativeLanguage.current = original
      NativeTheme.current = theme
      NSApp.appearance = appearance
      buildMenu()
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ result: Bool, _ test: String) throws {
      guard result else { throw BundleFailure("Language: " + test) }
    }
    func picker(_ view: NSView) -> NSPopUpButton? {
      if view.identifier?.rawValue == "language" { return view as? NSPopUpButton }
      for child in view.subviews { if let field = picker(child) { return field } }
      return nil
    }
    func switchTo(_ language: String, cancel: Bool = false) throws -> TodoScheduleDialog {
      host.showSettings()
      RunLoop.current.run(until: Date().addingTimeInterval(0.35))
      guard let sheet = window.attachedSheet, let settings = sheet.windowController as? SettingsPanel,
        let languagePicker = picker(sheet.contentView!), let choice = languagePicker.itemArray.first(where: {
          $0.representedObject as? String == language
        }) else { throw BundleFailure("Language: missing settings sheet") }
      languagePicker.select(choice)
      if cancel { settings.cancel() } else { settings.save() }
      let deadline = Date().addingTimeInterval(3)
      while host.formatPopover?.isShown != true && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
      }
      guard let result = host.formatPopover as? TodoScheduleDialog, result.isShown else {
        throw BundleFailure("Language: settings did not restore draft")
      }
      window.contentView?.layoutSubtreeIfNeeded()
      return result
    }
    window.makeKeyAndOrderFront(nil)
    host.setWorkspaceRoot(root)
    host.open(store.url)
    let session = host.current!, before = session.document
    host.toggleDetailPanel(.pomodoro, persist: false)
    let timer = host.pomodoroPane
    func buttonNames(_ view: NSView) -> [String] {
      let title = (view as? NSButton)?.title
      return [title].compactMap { $0 } + view.subviews.flatMap(buttonNames)
    }
    host.toggleCalendarWorkspace()
    let calendar = host.calendarWorkspace!
    let date = TodoDay("2026-12-14")!
    calendar.go(to: date)
    calendar.setMode(.week)
    calendar.newTask(start: date, end: date, from: 545, until: 645)
    guard let form = host.formatPopover as? TodoScheduleDialog else { throw BundleFailure("Language: no form") }
    form.title.stringValue = "新建待办"
    form.reminder.selectItem(at: 7)
    form.minutes.stringValue = "42"
    form.due.field.stringValue = "2026-12-"
    form.sync()
    let color = form.custom.color
    for (lang, cancel) in [("en",false),("zh",true),("zh",false)] {
      let draft = try switchTo(lang, cancel: cancel)
      let english = lang == "en" || cancel
      try check(NativeLanguage.current == (english ? "en" : "zh"), "applied language")
      try check(draft.title.stringValue == "新建待办" && draft.start.field.stringValue == date.key
        && draft.end.field.stringValue == date.key && draft.startTime.stringValue == "09:05"
        && draft.endTime.stringValue == "10:45" && draft.due.field.stringValue == "2026-12-"
        && draft.minutes.stringValue == "42" && draft.reminder.indexOfSelectedItem == 7
        && draft.custom.color == color && draft.allDay.state == .off, "preserve entered values, color and partial date")
      try check(draft.allDay.title == NativeLanguage.text("全天")
        && draft.reminder.titleOfSelectedItem == NativeLanguage.text("自定义")
        && calendar.titleButton.title == calendar.period.title
        && calendar.titleButton.title.contains(english ? "Dec" : "月")
        && calendar.reminderButton?.title == NativeLanguage.text("提醒")
        && host.todoModeControl.buttons[0].title == NativeLanguage.text("按文档"), "live toolbar, date and field translation")
      timer.refresh()
      let names = buttonNames(timer)
      try check(names.contains(english ? "Short break" : "短休息") && names.contains(english ? "Month" : "本月"),
        "timer and statistics controls")
      if english && !cancel {
        try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-calendar-en.png")
      }
    }
    host.formatPopover?.close()
    calendar.close()
    try check(host.current === session && session.document == before && !session.dirty, "draft not committed")
    print("PASS native live language: calendar toolbar and dates, todo forms, partial draft, cancel, English and Chinese.")
  }
}
