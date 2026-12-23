import AppKit
import KangarooCore

struct CalendarDropCell: Equatable {
  let day: TodoDay
  let minute: Int?
  var value: Int { day.ordinal * 1440 + (minute ?? 0) }
}

enum CalendarDragAction {
  case move, start, end, receive
}

extension TodoSchedule {
  static func calendarMinute(_ time: String) -> Int {
    (Int(time.prefix(2)) ?? 0)*60 + (Int(time.suffix(2)) ?? 0)
  }

  var externalDragMinutes: Int {
    guard let first = TodoDay(start), let last = TodoDay(end) else { return 60 }
    if allDay { return (last.ordinal-first.ordinal+1)*1440 }
    // FullCalendar's external duration is the elapsed local time across DST.
    let calendar = Calendar(identifier: .gregorian)
    func local(_ day: TodoDay, _ clock: String) -> Date? {
      let minutes = Self.calendarMinute(clock)
      return calendar.date(from: .init(year: day.year,month: day.month,day: day.day,hour: minutes/60,minute: minutes%60))
    }
    guard let a = local(first,startTime), let b = local(last,endTime), b > a else { return 60 }
    return Int(b.timeIntervalSince(a)/60)
  }

  static func afterDrag(_ action: CalendarDragAction, existing: TodoSchedule?, from origin: CalendarDropCell?,
    to target: CalendarDropCell) -> JSONValue? {
    var allDay = target.minute == nil
    let start: Int, end: Int
    if action == .receive {
      let duration = existing?.externalDragMinutes ?? 60
      start = target.value
      end = start + (allDay ? max(1,duration/1440)*1440 : duration)
    } else {
      guard let s = existing, let origin, let a = TodoDay(s.start), let b = TodoDay(s.end) else { return nil }
      let oldStart = a.ordinal*1440 + (s.allDay ? 0 : calendarMinute(s.startTime))
      let oldEnd = b.ordinal*1440 + (s.allDay ? 1440 : calendarMinute(s.endTime))
      if (origin.minute == nil) != allDay {
        guard action == .move else { return nil }
        start = target.value
        end = start + (allDay ? 1440 : 60)
      } else {
        allDay = s.allDay  // A timed event on the month grid retains its times.
        let delta = target.value-origin.value
        guard delta != 0 else { return nil }
        start = oldStart + (action == .end ? 0 : delta)
        end = oldEnd + (action == .start ? 0 : delta)
      }
    }
    guard start >= 0, end > start, let first = target.day.adding(days: start/1440-target.day.ordinal),
      let last = target.day.adding(days: (allDay ? end-1 : end)/1440-target.day.ordinal) else { return nil }
    func clock(_ value: Int) -> JSONValue {
      allDay ? .null : .string(String(format: "%02d:%02d",value%1440/60,value%60))
    }
    var value = existing?.calendarAttributes(diaryOwned: false) ?? .object([:])
    value["startDate"] = .string(first.key); value["endDate"] = .string(last.key)
    value["startTime"] = clock(start); value["endTime"] = clock(end); value["allDay"] = .bool(allDay)
    return value
  }
}

final class CalendarDragController {
  unowned let calendar: CalendarWorkspace
  init(_ calendar: CalendarWorkspace) { self.calendar = calendar }
  private var gesture: (item: WorkspaceTodo, action: CalendarDragAction, origin: CalendarDropCell?, point: NSPoint, hitOffset: NSPoint)?
  private(set) var dragging = false
  private let scroll = CalendarEdgeScroller()
  private weak var source: NSView?
  private var floating: NSImageView?
  private var imageOrigin = NSPoint.zero
  private var proposed: JSONValue?

  func begin(_ item: WorkspaceTodo, action: CalendarDragAction, at point: NSPoint, origin: CalendarDropCell?, source: NSView) {
    cancel()
    self.source = source
    // v3 reads MouseEvent.pageX/pageY on whole CSS pixels before computing
    // the clipped-card center. Keep that center fractional on later hits.
    let hitPoint = Self.hitPoint(point,action: action)
    let usesCard = action == .move && source.window === calendar.window
    let first = action != .receive && source.window === calendar.window ? calendar.grid.dropCell(at: hitPoint) : origin
    let offset = usesCard ? calendar.grid.moveHitOffset(at: hitPoint,source: source) : .zero
    gesture = (item,action,first,point,offset)
  }

  private static func hitPoint(_ point: NSPoint,action: CalendarDragAction) -> NSPoint {
    action == .receive ? point : NSPoint(x: floor(point.x),y: ceil(point.y))
  }

  func track(_ point: NSPoint) {
    guard let g = gesture else { return }
    guard dragging || hypot(point.x-g.point.x,point.y-g.point.y) >= 5 else { return }
    let started = !dragging
    if started && (g.action == .move || g.action == .receive), let source, let fromWindow = source.window,
      let toWindow = calendar.window, let container = toWindow.contentView, let rep = source.bitmapImageRepForCachingDisplay(in: source.bounds) {
      source.cacheDisplay(in: source.bounds,to: rep)
      let image = NSImage(size: source.bounds.size); image.addRepresentation(rep)
      let mirror = NSImageView(image: image)
      let screen = fromWindow.convertToScreen(source.convert(source.bounds,to: nil))
      mirror.frame = container.convert(toWindow.convertFromScreen(screen),from: nil)
      imageOrigin = mirror.frame.origin
      mirror.alphaValue = 0.75
      container.addSubview(mirror,positioned: .above,relativeTo: nil)
      floating = mirror
    }
    dragging = true
    scroll.update(in: calendar.grid,from: g.point,to: point) { [weak self] in self?.track($0) }
    let hit = Self.hitPoint(point,action: g.action)
    let cell = calendar.grid.dropCell(at: .init(x: hit.x+g.hitOffset.x,y: hit.y+g.hitOffset.y))
    let next = cell.flatMap { TodoSchedule.afterDrag(g.action,existing: g.item.entry.schedule,from: g.origin,to: $0) }
    let unchanged = cell != nil && cell == g.origin
    let shown = next.flatMap(TodoSchedule.init) ?? (unchanged ? g.item.entry.schedule : nil)
    if started || proposed != next || calendar.grid.previewSchedule != shown {
      proposed = next
      calendar.grid.preview(shown,item: g.item,action: g.action)
    }
    if let mirror = floating, let container = mirror.superview {
      let a = container.convert(g.point,from: nil), b = container.convert(point,from: nil)
      mirror.setFrameOrigin(.init(x: imageOrigin.x+b.x-a.x,y: imageOrigin.y+b.y-a.y))
      mirror.isHidden = cell?.minute != nil && shown != nil
    }
  }

  func finish(_ point: NSPoint) {
    defer { cancel() }
    guard dragging, let g = gesture else { return }
    track(point)
    guard var value = proposed else { return }
    let app = calendar.app
    if g.action == .receive {
      value["color"] = .string(app.nextCalendarColor())
    }
    app.performAfterAutomaticSaves {
      defer { app.deferredAutomaticSaveSession = app.current }
      do { _ = try app.editTodoSchedule(g.item,schedule: value,title: nil,checked: nil,recordCalendarUndo: true)
        app.refreshDocumentTodos()
      } catch { app.show(error) }
    }
  }

  func cancel() {
    scroll.stop()
    if dragging { calendar.grid.preview(nil,item: nil,action: nil) }
    floating?.removeFromSuperview(); floating = nil; source = nil
    gesture = nil; proposed = nil; dragging = false
  }
}
