import AppKit
import KangarooCore

extension NativeApp {
  func calendarDragChecks(in panel: CalendarWorkspace,root: URL,day: TodoDay) throws {
    func check(_ value: Bool, _ message: String) throws {
      if !value { throw BundleFailure("Calendar drag: " + message) }
    }
    let url = root.appendingPathComponent("drag.kangaroo")
    let store = try BundleStore.create(at: url)
    let source: JSONValue = .object(["startDate":.string(day.key),"endDate":.string(day.key),
      "startTime":.string("09:07"),"endTime":.string("10:22"),"allDay":.bool(false),"color":.string("#365db8"),"reminderMinutes":.number(15)])
    let task: JSONValue = .object(["type":.string("taskItem"),"attrs":.object(["taskId":.string("drag-test"),"checked":.bool(true),"calendar":source]),
      "content":.array([.paragraph("拖动测试")])])
    let doc: JSONValue = .object(["type":.string("doc"),"content":.array([.object(["type":.string("taskList"),"content":.array([task])])])])
    try store.save(doc)
    let session = Session(store)
    sessions.append(session)
    defer { sessions.removeAll { $0 === session } }
    panel.setMode(.week); panel.go(to: day); panel.refreshEvents()
    func entry() throws -> DocumentTodo {
      guard let entry = DocumentTodo.entries(in: try BundleStore(url: url).originalDocument).first else { throw BundleFailure("Missing dragged task") }
      return entry
    }
    func card(in view: NSView) -> NSView? {
      if let button = view as? NSButton, button.accessibilityLabel() == "取消完成：拖动测试" { return button.superview }
      return view.subviews.lazy.compactMap(card).first
    }
    func send(_ type: NSEvent.EventType,_ point: NSPoint) {
      let event = NSEvent.mouseEvent(with: type,location: point,modifierFlags: [],timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber,context: nil,eventNumber: 1,clickCount: 1,pressure: 1)!
      window.sendEvent(event)
    }
    let next = day.adding(days: 1)!
    func perform(_ at: (NSView)->CGPoint,_ dx: CGFloat,_ dy: CGFloat) throws {
      guard let v = card(in: panel.grid) else { throw BundleFailure("Calendar drag card missing") }
      let a = v.convert(at(v),to: nil), b = NSPoint(x: a.x+dx,y: a.y-dy)
      send(.leftMouseDown,a); send(.leftMouseDragged,b); send(.leftMouseUp,b)
    }
    let col = (panel.grid.bounds.width-46)/7
    try perform({ .init(x: $0.bounds.midX,y: $0.bounds.height*0.66) },col,13)
    var e = try entry()
    try check(e.schedule?.start == next.key && e.schedule?.startTime == "09:22" && e.schedule?.endTime == "10:37"
      && e.checked && e.schedule?.reminderMinutes == 15 && e.schedule?.color == "#365db8","move preserves off-grid minutes, duration and metadata")
    panel.undoSchedule()
    // Grabbing in the first quarter-hour of a full slot makes the moving
    // target use that slot's center while its delta starts at the grabbed cell.
    try perform({ .init(x: $0.bounds.midX,y: $0.bounds.height*0.40) },col,0)
    e = try entry()
    try check(e.schedule?.start == next.key && e.schedule?.startTime == "09:22" && e.schedule?.endTime == "10:37",
      "horizontal drag uses v3's clipped card center for subsequent hits")
    panel.undoSchedule()
    try perform({ .init(x: $0.bounds.midX,y: $0.bounds.maxY+1) },col,26)
    e = try entry()
    try check(e.schedule?.start == day.key && e.schedule?.end == next.key && e.schedule?.endTime == "10:52","end handle extends outside the card and resizes across columns")
    panel.undoSchedule()
    try perform({ .init(x: $0.bounds.midX,y: 2) },0,104)
    try check(calendarUndo == nil && (try entry()).schedule?.startTime == "09:07","invalid start resize leaves undo and document intact")
    let previousFilter = todoDateFilter
    defer { todoPreferences.set(previousFilter.rawValue,forKey: "todo.dateFilter"); refreshDocumentTodos() }
    todoPreferences.set(TodoDateFilter.completed.rawValue,forKey: "todo.dateFilter")
    refreshDocumentTodos()
    window.contentView?.layoutSubtreeIfNeeded()
    guard let row = todoRows.arrangedSubviews.compactMap({ $0 as? DocumentTodoRow }).first(where: { $0.dateSource?.url.path == url.path }),
      let label = row.todoLabel, let originalCard = card(in: panel.grid) else { throw BundleFailure("Missing sidebar drag source") }
    let from = label.convert(NSPoint(x: label.bounds.midX,y: label.bounds.midY),to: nil)
    var to = originalCard.convert(NSPoint(x: originalCard.bounds.midX,y: originalCard.bounds.midY),to: nil)
    to.x += col
    guard let target = panel.grid.dropCell(at: to), let minute = target.minute else { throw BundleFailure("Missing sidebar drop cell") }
    send(.leftMouseDown,from); send(.leftMouseDragged,to)
    try check(panel.grid.previewSchedule?.start == next.key && originalCard.alphaValue == 1,"sidebar previews without hiding existing event")
    send(.leftMouseUp,to)
    let received = try entry()
    try check(received.checked && received.schedule?.start == next.key && received.schedule?.reminderMinutes == 15
      && received.schedule.map { TodoSchedule.calendarMinute($0.startTime) == minute && TodoSchedule.calendarMinute($0.endTime) == minute+75
        && WorkspaceTodo.calendarColors.contains($0.color) } == true,"external drop retains elapsed time, metadata and checked state")
    panel.undoSchedule()
    try check(try entry().schedule == TodoSchedule(source), "undo external drop restores original color and schedule")
    let receiving = TodoSchedule.afterDrag(.receive,existing: e.schedule,from: nil,to: .init(day: day,minute: nil))
    try check(receiving?["allDay"].bool == true && receiving?["endDate"].string == day.key, "external timespan uses exclusive all-day end")
  }
}

extension NativeApp {
  func calendarSelectionChecks(_ panel: CalendarWorkspace) throws {
    func check(_ ok: Bool,_ message: String) throws {
      if !ok { throw BundleFailure("Calendar selection: " + message) }
    }
    let grid = panel.grid
    panel.go(to: TodoDay("2027-03-09")!)
    guard let scroll = grid.subviews.compactMap({ $0 as? NSScrollView }).first, let body = scroll.documentView else {
      throw BundleFailure("Missing selection grid")
    }
    func point(_ column: Int,_ minute: Int) -> NSPoint {
      body.convert(.init(x: 46+(grid.bounds.width-46)/7*(CGFloat(column)+0.5),y: CGFloat(minute)/30*26+3),to: nil)
    }
    func send(_ type: NSEvent.EventType,_ point: NSPoint,_ time: Double) {
      window.sendEvent(NSEvent.mouseEvent(with: type,location: point,modifierFlags: [],timestamp: time,
        windowNumber: window.windowNumber,context: nil,eventNumber: 1,clickCount: 1,pressure: 1)!)
    }
    let a = point(1,11*60+15), b = point(3,9*60+15), outside = grid.convert(.init(x: -15,y: 11),to: nil)
    send(.leftMouseDown,b,1); send(.leftMouseDragged,a,1.1)
    try check(grid.dateSelection.range?.first.day.key == "2027-03-09" && grid.dateSelection.range?.last.day.key == "2027-03-11",
      "reverse cross-column live range")
    send(.leftMouseDragged,outside,1.2)
    try check(grid.dateSelection.range == nil,"preview removed outside grid")
    send(.leftMouseDragged,a,1.3); send(.leftMouseUp,a,1.4)
    guard let form = formatPopover as? TodoScheduleDialog, form.isShown else { throw BundleFailure("Missing selection form") }
    try check(form.start.field.stringValue == "2027-03-09" && form.end.field.stringValue == "2027-03-11"
      && form.startTime.stringValue == "11:15" && form.endTime.stringValue == "09:30" && grid.dateSelection.range == nil,
      "drag includes final slot, removes preview and opens form")
    form.close()
    send(.leftMouseDown,a,2); send(.leftMouseDragged,outside,2.1); send(.leftMouseUp,outside,2.2)
    try check(formatPopover?.isShown != true && grid.dateSelection.range == nil,"invalid release cancels")
    send(.leftMouseDown,a,3); send(.leftMouseUp,a,3.01)
    try check(formatPopover?.isShown != true,"single click leaves grid open")
    let near = NSPoint(x: a.x+16,y: a.y)
    send(.leftMouseDown,near,3.2); send(.leftMouseUp,near,3.21)
    guard let clickForm = formatPopover as? TodoScheduleDialog, clickForm.isShown else { throw BundleFailure("Missing double-click form") }
    try check(clickForm.startTime.stringValue == "11:15" && clickForm.endTime.stringValue == "12:15",
      "two clicks on the same slot create one hour despite AppKit clickCount of one")
    clickForm.close()
  }
}
