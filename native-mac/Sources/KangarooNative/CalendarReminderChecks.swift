import AppKit
import KangarooCore

extension NativeApp {
  func calendarReminderChecks(_ calendar: CalendarWorkspace,root: URL,now: Date) throws {
    func check(_ ok: Bool,_ label: String) throws { if !ok { throw BundleFailure("Reminder: "+label) } }
    let previous = reminders
    reminders = CalendarReminders(todoPreferences)
    defer { formatPopover?.close(); reminders = previous; calendar.updateReminders() }
    let raw: JSONValue = .object(["startDate":.string("2025-01-01"),"endDate":.string("2025-01-01"),
      "allDay":.bool(true),"reminderMinutes":.number(15)])
    let url = root.appendingPathComponent("测试.kangaroo")
    let task = JSONValue.object(["type":.string("taskItem"),"attrs":.object(["calendar":raw,"id":.string("stable")]),
      "content":.array([.paragraph("原文任务")])])
    let doc: JSONValue = .object(["type":.string("doc"),"content":.array([.object(["type":.string("taskList"),"content":.array([task])])])])
    let todo = WorkspaceTodo(url: url,entry: DocumentTodo.entries(in: doc)[0])
    var notifications: [String] = []
    func tick(_ date: Date) {
      reminders.check(root: root,todos: [todo],now: date) { notifications.append($0.body) }
      calendar.updateReminders()
    }
    let reminder = CalendarReminder(root: root,todo: todo)!
    let parts = try JSONSerialization.jsonObject(with: Data(reminder.key.utf8)) as? [Any]
    try check(parts?.count == 7 && parts?[2] as? String == "stable" && parts?[4] is NSNull,"stored all-day task identity")
    let due = reminder.dueAt
    try check(Calendar.current.component(.hour,from: due) == 8 && Calendar.current.component(.minute,from: due) == 45,"all-day local 09:00 minus lead")
    tick(due.addingTimeInterval(-0.001))
    try check(reminders.pending.isEmpty && notifications.isEmpty,"millisecond before due")
    tick(due); tick(now)
    try check(notifications == ["原文任务 · 测试"] && reminders.pending.count == 1 && calendar.reminderButton?.title == "提醒 1","fire once at boundary")
    func button(_ view: NSView,_ title: String) -> NSButton? {
      if let b = view as? NSButton,b.title == title { return b }
      return view.subviews.lazy.compactMap { button($0,title) }.first
    }
    calendar.reminderButton?.performClick(nil)
    guard let panel = formatPopover as? CalendarReminderPanel, let view = panel.contentViewController?.view else { throw BundleFailure("Missing reminder panel") }
    try check((window.firstResponder as? NSButton)?.title == "打开","first reminder receives focus")
    button(view,"10 分钟后")?.performClick(nil)
    try check(reminders.pending.isEmpty && panel.isShown && button(view,"打开") == nil && calendar.reminderButton?.title == "提醒","snooze leaves empty panel open")
    tick(now.addingTimeInterval(599.999))
    try check(notifications.count == 1,"snooze until boundary")
    tick(now.addingTimeInterval(600))
    try check(notifications.count == 2 && button(view,"打开") == nil,"toolbar updates, open panel retains snapshot")
    panel.close(); calendar.showReminders()
    guard let revised = formatPopover?.contentViewController?.view else { throw BundleFailure("Missing reopened reminder panel") }
    button(revised,"知道了")?.performClick(nil)
    reminders = CalendarReminders(todoPreferences)
    tick(now.addingTimeInterval(1200))
    try check(reminders.pending.isEmpty && notifications.count == 2,"dismissal survives recreation")
    print("PASS native calendar reminders: due boundary, repeat suppression, snooze, persisted dismissal, toolbar and modal snapshot.")
  }
}
