import AppKit

/// Scrolls the time or month grid while a held pointer approaches its edge.
final class CalendarEdgeScroller {
  private var timer: Timer?, point: NSPoint?
  private var movedUp = false, movedDown = false
  func update(in grid: CalendarGrid, from start: NSPoint, to current: NSPoint, didScroll: @escaping (NSPoint) -> Void) {
    let previous = point ?? start
    movedUp = movedUp || current.y > previous.y
    movedDown = movedDown || current.y < previous.y
    point = current
    guard timer == nil else { return }
    var last = ProcessInfo.processInfo.systemUptime
    let timer = Timer(timeInterval: 1.0/60,repeats: true) { [weak self, weak grid] timer in
      guard let self, let grid, let point = self.point else { timer.invalidate(); return }
      let now = ProcessInfo.processInfo.systemUptime
      let elapsed = now-last
      last = now
      if grid.scrollDuringDrag(at: point,movedUp: self.movedUp,movedDown: self.movedDown,elapsed: elapsed) { didScroll(point) }
    }
    self.timer = timer
    RunLoop.main.add(timer,forMode: .common)
  }
  func stop() {
    timer?.invalidate(); timer = nil; point = nil; movedUp = false; movedDown = false
  }
}

struct CalendarCellRange: Equatable {
  let first: CalendarDropCell, last: CalendarDropCell
  init?(_ a: CalendarDropCell, _ b: CalendarDropCell?) {
    guard let b, (a.minute == nil) == (b.minute == nil) else { return nil }
    (first,last) = a.value <= b.value ? (a,b) : (b,a)
  }
}

final class CalendarDateSelection {
  unowned let grid: CalendarGrid
  init(_ grid: CalendarGrid) { self.grid = grid }
  private var origin: (point: NSPoint, cell: CalendarDropCell)?
  private var previousClick: (cell: CalendarDropCell, time: TimeInterval)?
  private var dragging = false
  private let scroll = CalendarEdgeScroller()
  private(set) var range: CalendarCellRange? {
    didSet { if oldValue != range { grid.showSelection(range) } }
  }

  func begin(_ point: NSPoint) {
    clear()
    if let cell = grid.dropCell(at: point) { origin = (point,cell) }
  }
  func track(_ point: NSPoint) {
    guard let origin, dragging || hypot(point.x-origin.point.x,point.y-origin.point.y) >= 6 else { return }
    dragging = true
    scroll.update(in: grid,from: origin.point,to: point) { [weak self] in self?.track($0) }
    range = CalendarCellRange(origin.cell,grid.dropCell(at: point))
  }
  func finish(_ point: NSPoint,time: TimeInterval) {
    guard let origin else { return }
    track(point)
    let single = !dragging
    var target = range
    if grid.dropCell(at: point) == origin.cell {
      // v3 reports a date click whenever down and up hit the same slot,
      // including after dragging away and returning to it.
      if let click = previousClick, click.cell == origin.cell, time >= click.time, time-click.time < 0.5 {
        previousClick = nil
        if single { target = CalendarCellRange(origin.cell,origin.cell) }
      } else { previousClick = (origin.cell,time) }
    }
    clear()
    guard let target, let calendar = grid.calendar else { return }
    if let start = target.first.minute, let end = target.last.minute {
      let finish = end+(single ? 60 : 15)
      guard let day = target.last.day.adding(days: finish/1440) else { return }
      calendar.newTask(start: target.first.day,end: day,from: start,until: finish%1440)
    } else { calendar.newTask(start: target.first.day,end: target.last.day) }
  }
  func clear() {
    scroll.stop(); origin = nil; dragging = false; range = nil
  }
}
