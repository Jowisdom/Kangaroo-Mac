import AppKit
import UserNotifications

struct CalendarReminder: Equatable {
  let key: String, todo: WorkspaceTodo, dueAt: Date
  init?(root: URL, todo: WorkspaceTodo) {
    guard !todo.entry.checked, let s = todo.entry.schedule, let minutes = s.reminderMinutes,
      let day = TodoDay(s.start) else { return nil }
    let clock = s.allDay ? 540 : TodoSchedule.calendarMinute(s.startTime)
    let cal = Calendar(identifier: .gregorian)
    guard let start = cal.date(from: .init(year: day.year,month: day.month,day: day.day,hour: clock/60,minute: clock%60)) else { return nil }
    let identity = todo.entry.id.isEmpty ? "kind:" + String(todo.entry.ordinal) : todo.entry.id
    let tuple: [Any] = [root.path,todo.url.path,identity,s.start,s.allDay ? NSNull() as Any : s.startTime as Any,s.allDay,minutes]
    guard let data = try? JSONSerialization.data(withJSONObject: tuple,options: [.withoutEscapingSlashes]),
      let key = String(data: data,encoding: .utf8) else { return nil }
    self.key = key; self.todo = todo
    dueAt = start.addingTimeInterval(-Double(minutes)*60)
  }
  var body: String { (todo.entry.text.isEmpty ? NativeLanguage.text("待办") : todo.entry.text) + " · " + todo.title }
}

final class CalendarReminders {
  static let storageKey = "kangaroo.calendar.reminders.v1"
  struct Record: Codable { var firedAt: Double?, pending: Bool?, dismissed: Bool?, snoozeUntil: Double? }
  let preferences: UserDefaults
  private var records: [String:Record]
  private(set) var pending: [CalendarReminder] = []
  init(_ preferences: UserDefaults) {
    self.preferences = preferences
    let data = preferences.string(forKey: Self.storageKey)?.data(using: .utf8) ?? Data()
    records = (try? JSONDecoder().decode([String:Record].self,from: data)) ?? [:]
  }
  private func save() {
    if let data = try? JSONEncoder().encode(records) { preferences.set(String(decoding: data,as: UTF8.self),forKey: Self.storageKey) }
  }
  func check(root: URL,todos: [WorkspaceTodo],now: Date,notify: (CalendarReminder)->Void) {
    let current = todos.compactMap { CalendarReminder(root: root,todo: $0) }
    let time = floor(now.timeIntervalSince1970*1000)
    for item in current where item.dueAt <= now {
      let r = records[item.key]
      guard r?.dismissed != true, (r?.snoozeUntil ?? 0) <= time,
        (r?.firedAt ?? 0) == 0 || r?.snoozeUntil != nil else { continue }
      records[item.key] = Record(firedAt: time,pending: true)
      save()
      notify(item)
    }
    pending = current.filter { records[$0.key]?.pending == true && records[$0.key]?.dismissed != true }
  }
  func dismiss(_ key: String) {
    guard records[key] != nil else { return }
    records[key]?.dismissed = true; records[key]?.pending = false
    pending.removeAll { $0.key == key }; save()
  }
  func snooze(_ key: String,minutes: Int = 10,now: Date) {
    guard records[key] != nil else { return }
    records[key]?.snoozeUntil = floor(now.timeIntervalSince1970*1000) + Double(max(1,min(1440,minutes)))*60000
    records[key]?.dismissed = false; records[key]?.pending = false
    pending.removeAll { $0.key == key }; save()
  }
}

final class CalendarNotificationDelivery: NSObject, UNUserNotificationCenterDelegate {
  weak var owner: NativeApp?
  private var waiting: [CalendarReminder] = []
  private var requesting = false
  func connect(to app: NativeApp) {
    owner = app
    if Bundle.main.bundleURL.pathExtension == "app" { UNUserNotificationCenter.current().delegate = self }
  }
  func deliver(_ reminder: CalendarReminder) {
    guard Bundle.main.bundleURL.pathExtension == "app" else { return }
    let center = UNUserNotificationCenter.current()
    waiting.append(reminder)
    guard !requesting else { return }
    requesting = true
    center.requestAuthorization(options: [.alert,.sound]) { [weak self] allowed,_ in
      DispatchQueue.main.async {
        guard let self else { return }
        let items = self.waiting; self.waiting.removeAll(); self.requesting = false
        guard allowed else { return }
        for item in items {
          let content = UNMutableNotificationContent()
          content.title = NativeLanguage.text("待办提醒"); content.body = String(decoding: item.body.utf16.prefix(500),as: UTF16.self)
          content.sound = .default; content.userInfo = ["key":item.key]
          center.add(UNNotificationRequest(identifier: UUID().uuidString,content: content,trigger: nil))
        }
      }
    }
  }
  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions)->Void) { completionHandler([.banner,.sound]) }
  func userNotificationCenter(_ center: UNUserNotificationCenter,didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping ()->Void) {
    let key = response.notification.request.content.userInfo["key"] as? String ?? ""
    DispatchQueue.main.async { [weak self] in self?.owner?.openCalendarNotification(key); completionHandler() }
  }
}

extension NativeApp {
  func startCalendarReminders() {
    guard reminderTimer == nil else { return }
    calendarDelivery.connect(to: self)
    workspaceTodos.use(workspace)
    reminderTimer = Timer.scheduledTimer(withTimeInterval: 30,repeats: true) { [weak self] _ in self?.scanCalendarReminders() }
    scheduleReminderScan(after: 3)
  }
  func scheduleReminderScan(after delay: TimeInterval = 0.5) {
    guard reminderTimer != nil else { return }
    reminderScanTimer?.invalidate()
    reminderScanTimer = Timer.scheduledTimer(withTimeInterval: delay,repeats: false) { [weak self] _ in self?.scanCalendarReminders() }
  }
  func scanCalendarReminders() {
    guard let root = workspace, !rendererClosed else { return }
    workspaceTodos.use(root)
    if workspaceTodos.refreshing { reminderWaitingForIndex = true; return }
    reminderWaitingForIndex = false
    reminders.check(root: root,todos: workspaceTodos.all(in: self),now: dateTodoClock()) { [self] item in
      if let notify = deliverCalendarReminder { notify(item) } else { calendarDelivery.deliver(item) }
    }
    calendarWorkspace?.updateReminders()
  }
  func stopCalendarReminders() {
    reminderWaitingForIndex = false
    reminderTimer?.invalidate(); reminderTimer = nil
    reminderScanTimer?.invalidate(); reminderScanTimer = nil
  }
  func openCalendarNotification(_ key: String) {
    let host = revealAppWindow()
    if let item = host.reminders.pending.first(where: { $0.key == key }) {
      host.calendarWorkspace?.close()
      host.openWorkspaceTodo(item.todo)
    }
  }
}
