import AppKit
import KangarooCore

private struct CalendarSegment {
  var item: WorkspaceTodo
  var column: Int
  var span = 1
  var row = 0
  var lane = 0
  var lanes = 1
  var from = 0
  var until = 0
}

private final class CalendarDiaryButton: BorderlessButton {
  override var acceptsFirstResponder: Bool { true }
  var revealOnHover = false
  var hoveringDay = false { didSet { needsDisplay = true } }
  override func draw(_ dirtyRect: NSRect) {
    guard !revealOnHover || hoveringDay || showsKeyboardFocus else { return }
    if hoveringDay && revealOnHover {
      NativeTheme.color("accent").withAlphaComponent(0.12).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }
    super.draw(dirtyRect)
  }
  var openDiary: (() -> Void)?
  var dateMenu: (() -> NSMenu?)?
  override func menu(for event: NSEvent) -> NSMenu? { dateMenu?() }
  override func mouseDown(with event: NSEvent) {
    keyboardFocus = false
    if event.modifierFlags.contains(.control), let menu = dateMenu?() { NSMenu.popUpContextMenu(menu,with: event,for: self) }
    else if event.clickCount == 2 { openDiary?() }
  }
  override func accessibilityPerformPress() -> Bool { openDiary?(); return true }
  override func keyDown(with event: NSEvent) {
    if [36,49,76].contains(event.keyCode) { openDiary?() } else { super.keyDown(with: event) }
  }
}

private final class CalendarEventOutline: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  init(around rect: NSRect) {
    super.init(frame: rect.insetBy(dx: -4,dy: -4))
    setAccessibilityElement(false)
    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.borderWidth = 3
    layer?.borderColor = NativeTheme.color("accent-strong").cgColor
    layer?.shadowOpacity = 0.55
    layer?.shadowColor = NativeTheme.color("accent").cgColor
    layer?.shadowOffset = .zero
    layer?.shadowRadius = 4
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      let pulse = CABasicAnimation(keyPath: "shadowRadius")
      pulse.fromValue = 4; pulse.toValue = 9; pulse.duration = 0.5
      pulse.autoreverses = true; pulse.repeatCount = 3
      layer?.add(pulse,forKey: "locate")
    }
  }
  required init?(coder: NSCoder) { fatalError() }
}

private class CalendarDragPreview: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class CalendarSelectionFill: CalendarDragPreview {}

private final class CalendarEventView: NSView {
  override var acceptsFirstResponder: Bool { true }
  var vertical = false, resizeStart = false, resizeEnd = false
  var popupDay: TodoDay?
  private let check = CalendarEventCheckbox()
  private var tint = NSColor.clear, ink = NSColor.labelColor, secondary = NSColor.secondaryLabelColor
  private var name = "", time = ""
  private var sourceIcon: NSImage?
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 6
    layer?.masksToBounds = true
    setAccessibilityRole(.group)
    check.setButtonType(.switch)
    check.isBordered = false
    check.target = self
    check.action = #selector(toggle(_:))
    check.controlSize = .small
    check.focusRingType = .none
    addSubview(check)
  }
  required init?(coder: NSCoder) { fatalError() }

  func configure(time: String, diary: Bool, icon: NSImage?) {
    sourceIcon = icon
    self.time = time
    let checked = item.entry.checked
    name = item.entry.text.isEmpty ? NativeLanguage.text("（空的待办）") : item.entry.text
    let source = NativeLanguage.text(diary ? "日记待办" : "文档待办")
    let description = time.isEmpty ? name : time + "  " + name
    toolTip = description + " · " + source + " · " + item.title
    setAccessibilityLabel(toolTip)
    let size = min(16, bounds.height, max(0, bounds.width-7))
    let checkX = narrowLane ? floor((bounds.width-size+3)/2) : 6
    check.frame = NSRect(x: checkX, y: tall ? 5 : floor((bounds.height-size)/2), width: size, height: size)
    check.state = checked ? .on : .off
    check.setAccessibilityLabel(NativeLanguage.text(checked ? "取消完成：" : "完成：") + name)
    tint = item.calendarColor()
    layer?.cornerRadius = vertical ? 7 : 5
    refreshColors()
  }
  func refreshColors() {
    guard let calendar else { return }
    let colors = calendar.app.calendarAppearance.colors(for: tint, checked: item.entry.checked, palette: NativeTheme.current)
    layer?.backgroundColor = colors.surface.cgColor
    ink = colors.ink
    secondary = colors.time
    let outline = NativeTheme.composite(ink.withAlphaComponent(0.5), over: colors.surface)
    check.ink = NativeTheme.readableInk(outline, on: colors.surface, minimum: 3)
    updateOutline()
    needsDisplay = true
  }
  private var tall: Bool { !time.isEmpty && bounds.height >= 42 }
  private var narrowLane: Bool { tall && bounds.width < 68 }
  private var hovered = false
  private func updateOutline() {
    let focus = window?.firstResponder === self
    layer?.borderWidth = focus ? 1.5 : hovered ? 1 : 0
    layer?.borderColor = (focus ? NativeTheme.color("accent-strong") : secondary.withAlphaComponent(0.65)).cgColor
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { hovered = true; updateOutline() }
  override func mouseExited(with event: NSEvent) { hovered = false; updateOutline() }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    hovered = false
    updateOutline()
  }
  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    layer?.borderWidth = 1.5
    layer?.borderColor = NativeTheme.color("accent-strong").cgColor
    return true
  }
  override func resignFirstResponder() -> Bool {
    guard super.resignFirstResponder() else { return false }
    layer?.borderWidth = 0
    return true
  }
  override func keyDown(with event: NSEvent) {
    if [36,76].contains(event.keyCode) { openSource() }
    else { super.keyDown(with: event) }
  }
  private func openSource() {
    guard let calendar, let item else { return }
    calendar.close()
    calendar.app.openWorkspaceTodo(item)
  }
  override func draw(_ dirtyRect: NSRect) {
    let checked = item.entry.checked
    tint.withAlphaComponent(checked ? 0.5 : 1).setFill()
    NSRect(x: 0, y: 0, width: 3, height: bounds.height).fill()
    let p = NSMutableParagraphStyle()
    p.lineBreakMode = .byTruncatingTail
    let roomy = tall && bounds.width >= 220
    let size: CGFloat = narrowLane ? 10.5 : roomy ? 14 : tall && vertical ? 12.5 : 11.5
    var attributes: [NSAttributedString.Key: Any] = [.paragraphStyle: p, .foregroundColor: ink,
      .font: NSFont.systemFont(ofSize: size, weight: tall && !checked ? .semibold : .medium)]
    if checked { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
    let clockAttributes: [NSAttributedString.Key: Any] = [.paragraphStyle: p, .foregroundColor: secondary,
      .font: NSFont.monospacedDigitSystemFont(ofSize: roomy ? 12 : 10.5, weight: .medium)]
    let icon = sourceIcon != nil && (roomy || (!tall && bounds.width >= 180))
    let right: CGFloat = icon ? 22 : 5
    var x: CGFloat = 24
    var y = max(0, floor((bounds.height - 15)/2))
    if tall {
      // Stack the title and checkbox in slim lanes. Reserve clock space only
      // where at least a complete start time and one line of text can fit.
      x = narrowLane ? 5 : 24
      y = narrowLane ? 23 : 5
      let width = bounds.width - x - (narrowLane ? 1 : right)
      let full = (time as NSString).size(withAttributes: clockAttributes).width
      let stamp = full + 14 <= bounds.width ? time : String(time.prefix(5))
      let showClock = bounds.width >= 43 && bounds.height - y >= 34
      let room = bounds.height - y - (showClock ? 18 : 2)
      var textHeight: CGFloat = 16
      if width > 0 {
        let multiline = NSMutableParagraphStyle()
        multiline.lineBreakMode = narrowLane ? .byCharWrapping : .byWordWrapping
        attributes[.paragraphStyle] = multiline
        let title = NSAttributedString(string: name, attributes: attributes)
        let area = NSRect(x: x, y: y, width: width, height: min(52, room))
        let options: NSString.DrawingOptions = narrowLane ? [.usesLineFragmentOrigin] :
          [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        title.draw(with: area, options: options)
        textHeight = ceil(title.boundingRect(with: area.size, options: options).height)
      }
      let clockY = min(bounds.height - 17, y + max(18, textHeight + 2))
      if showClock {
        (stamp as NSString).draw(in: .init(x: 6, y: clockY, width: bounds.width-10, height: 16), withAttributes: clockAttributes)
      }
      if roomy {
        let font = NSFont.systemFont(ofSize: 11.5)
        (item.title as NSString).draw(in: .init(x: 104, y: clockY, width: bounds.width-112, height: 16),
          withAttributes: [.font: font, .paragraphStyle: p, .foregroundColor: ink])
      }
    } else if !time.isEmpty, bounds.height >= 18 {
      let stamp = String(time.prefix(5))
      let width = ceil((stamp as NSString).size(withAttributes: clockAttributes).width)
      let available = bounds.width - x - right
      if available >= width + 45 {
        (stamp as NSString).draw(in: .init(x: x, y: y + 1, width: width, height: 14), withAttributes: clockAttributes)
        x += width + 5
      }
    }
    if !tall {
      let width = bounds.width-x-right
      if width < 32 { p.lineBreakMode = .byClipping }
      (name as NSString).draw(in: .init(x: x, y: y, width: max(0, width), height: 18), withAttributes: attributes)
    }
    if icon {
      sourceIcon?.draw(in: NSRect(x: bounds.width-17, y: y+1, width: 11, height: 13), from: .zero,
        operation: .sourceOver, fraction: 0.8, respectFlipped: true, hints: nil)
    }
  }
  private func edge(_ start: Bool) -> NSRect {
    if vertical { return .init(x: 3,y: start ? -4 : bounds.height-4,width: max(0,bounds.width-3),height: 8) }
    return .init(x: start ? -1 : bounds.width-4,y: 0,width: 8,height: bounds.height)
  }
  override func resetCursorRects() {
    super.resetCursorRects()
    for (enabled,start) in [(resizeStart,true),(resizeEnd,false)] where enabled {
      addCursorRect(edge(start),cursor: vertical ? .resizeUpDown : .resizeLeftRight)
    }
  }
  private func calendarPoint(_ event: NSEvent) -> NSPoint {
    if let window, let main = calendar?.window, window !== main {
      return main.convertPoint(fromScreen: window.convertPoint(toScreen: event.locationInWindow))
    }
    return event.locationInWindow
  }
  override func mouseDragged(with event: NSEvent) { calendar?.drag.track(calendarPoint(event)) }
  override func mouseUp(with event: NSEvent) { calendar?.drag.finish(calendarPoint(event)) }

  var item: WorkspaceTodo!
  weak var calendar: CalendarWorkspace?
  override var isFlipped: Bool { true }
  override func mouseDown(with event: NSEvent) {
    guard let calendar else { return }
    if event.clickCount == 1 {
      let point = calendarPoint(event), local = convert(event.locationInWindow,from: nil)
      let action: CalendarDragAction = resizeStart && edge(true).contains(local) ? .start :
        resizeEnd && edge(false).contains(local) ? .end : .move
      if let origin = popupDay.map({ CalendarDropCell(day: $0,minute: nil) }) ?? calendar.grid.dropCell(at: point) {
        calendar.drag.begin(item,action: action,at: point,origin: origin,source: self)
      }
    } else if event.clickCount == 2 {
      openSource()
    }
  }
  override func rightMouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow,from: nil)
    if subviews.contains(where: { $0 is NSButton && $0.frame.contains(point) }) { return }
    calendar?.app.showTodoSchedule(item)
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    let local = convert(point,from: superview)
    if hit === check { return hit }
    if !isHidden && alphaValue > 0 && ((resizeStart && edge(true).contains(local)) || (resizeEnd && edge(false).contains(local))) { return self }
    return hit
  }
  @objc func toggle(_ button: NSButton) {
    guard let app = calendar?.app, let source = item else { return }
    // This control may display another event by the time saving finishes.
    let checked = button.state == .on
    app.performAfterAutomaticSaves { [weak self] in
      defer { app.deferredAutomaticSaveSession = app.current }
      do { try app.mutateWorkspaceTodo(source, checked: checked); app.refreshDocumentTodos() }
      catch {
        if self?.item == source { button.state = source.entry.checked ? .on : .off }
        app.show(error)
      }
    }
  }
}

private final class CalendarEventCheckbox: ThemedButton {
  var ink = NSColor.labelColor { didSet { needsDisplay = true } }
  override var acceptsFirstResponder: Bool { isEnabled }
  override func draw(_ dirtyRect: NSRect) {
    let accent = NativeTheme.color("accent-strong")
    let side = min(12, bounds.width - 2, bounds.height - 2)
    guard side > 0 else { return }
    let box = NSBezierPath(roundedRect: .init(x: bounds.midX - side/2, y: bounds.midY - side/2,
      width: side, height: side), xRadius: 3.5, yRadius: 3.5)
    if state == .on {
      accent.setFill()
      box.fill()
      let mark = NSBezierPath()
      mark.move(to: .init(x: bounds.midX-3, y: bounds.midY))
      let up: CGFloat = isFlipped ? -1 : 1
      mark.line(to: .init(x: bounds.midX-1, y: bounds.midY-2*up))
      mark.line(to: .init(x: bounds.midX+3, y: bounds.midY+2*up))
      mark.lineCapStyle = .round
      mark.lineJoinStyle = .round
      mark.lineWidth = 1.5
      NativeTheme.contrastingInk(for: accent).setStroke()
      mark.stroke()
    } else {
      (isHighlighted ? accent : ink).setStroke()
      box.lineWidth = 1.15
      box.stroke()
    }
    drawKeyboardFocus(radius: 4)
  }
}

private final class CalendarScroll: NSScrollView {
  weak var calendar: CalendarWorkspace?
  private var swipeDistance: CGFloat = 0
  private var changedWeek = false
  override func scrollWheel(with event: NSEvent) {
    let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
    let horizontal = abs(dx) > abs(dy)
    if calendar?.period.mode == .week, !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control) {
      // A trackpad delivers many deltas and a momentum tail for one swipe.
      // Consume the tail after navigating, without swallowing ordinary time scrolling.
      if event.phase.contains(.began) { swipeDistance = 0; changedWeek = false }
      let gesture = !event.phase.isEmpty || !event.momentumPhase.isEmpty
      if gesture && changedWeek { return }
      let delta = horizontal ? dx : dy
      let atEdge = dy > 0 ? contentView.bounds.minY <= 1 : contentView.bounds.maxY >= (documentView?.bounds.maxY ?? 0)-1
      if delta != 0 && (horizontal || event.modifierFlags.contains(.shift) || atEdge) {
        if gesture {
          guard event.momentumPhase.isEmpty else { super.scrollWheel(with: event); return }
          swipeDistance += delta
          guard abs(swipeDistance) >= 26 else { return }
          changedWeek = true
        }
        calendar?.advance((gesture ? swipeDistance : delta) < 0 ? 1 : -1)
        return
      }
    }
    super.scrollWheel(with: event)
  }
}

private final class CalendarSurface: NSView {
  weak var grid: CalendarGrid?
  var header = false
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    if !header {
      addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited,
        .mouseMoved, .inVisibleRect], owner: self))
    }
  }
  override func mouseMoved(with event: NSEvent) { grid?.hoverDay(at: convert(event.locationInWindow, from: nil)) }
  override func mouseExited(with event: NSEvent) { grid?.hoverDay(at: nil) }
  override var acceptsFirstResponder: Bool { !header }
  override func keyDown(with event: NSEvent) {
    if grid?.scrollTimeArea(event.keyCode) == true { return }
    super.keyDown(with: event)
  }
  override var isFlipped: Bool { true }
  override func menu(for event: NSEvent) -> NSMenu? {
    let point = convert(event.locationInWindow,from: nil)
    guard hitTest(superview?.convert(event.locationInWindow,from: nil) ?? point) === self else { return nil }
    return grid?.dayMenu(at: point,header: header)
  }
  override func draw(_ dirtyRect: NSRect) { grid?.drawGrid(in: self, header: header, dirty: dirtyRect) }
  override func mouseDown(with event: NSEvent) {
    grid?.dateSelection.begin(event.locationInWindow)
  }
  override func mouseDragged(with event: NSEvent) { grid?.dateSelection.track(event.locationInWindow) }
  override func mouseUp(with event: NSEvent) { grid?.dateSelection.finish(event.locationInWindow,time: event.timestamp) }
}

final class CalendarGrid: NSView {
  var keyboardStops: [NSView] {
    func controls(in surface: NSView) -> [NSView] {
      let views = surface.subviews.filter { $0 is CalendarEventView || $0 is NSButton }
      func cell(_ view: NSView) -> Int {
        let row = month ? Int(view.frame.minY/monthRow) : 0
        return row*cols + Int(max(0,view.frame.minX-axis)/col)
      }
      let ordered = views.sorted { a,b in
        if cell(a) != cell(b) { return cell(a) < cell(b) }
        return a.frame.minY < b.frame.minY
      }
      return ordered.flatMap { view -> [NSView] in
        if view is CalendarEventView { return [view] + view.subviews.filter { $0 is NSButton } }
        return [view]
      }
    }
    if month { return controls(in: body) }
    let diaries = header.subviews.filter { $0 is CalendarDiaryButton }
    let allDay = controls(in: header).filter { !($0 is CalendarDiaryButton) }
    let timed = controls(in: body)
    return diaries + allDay + (timed.isEmpty ? [body] : timed)
  }
  lazy var dateSelection = CalendarDateSelection(self)
  weak var calendar: CalendarWorkspace?
  private let header = CalendarSurface(), body = CalendarSurface(), scroll = CalendarScroll()
  private(set) var dates: [TodoDay] = []
  private(set) var visibleMonth: TodoDay?
  private var rebuilding = false, sizeAtLayout = NSSize.zero
  private var labels: [CalendarSegment] = [], timed: [CalendarSegment] = []
  private var allDayRows = 1
  private var mountedWeeks = 0..<0
  private var spareDiaryButtons: [CalendarDiaryButton] = []
  private weak var hoveredDiary: CalendarDiaryButton?
  fileprivate func hoverDay(at point: NSPoint?) {
    var next: CalendarDiaryButton?
    if month, let point, body.visibleRect.contains(point) {
      let index = Int(point.y/monthRow)*cols + Int(point.x/col)
      if hoveredDiary?.tag == index { return }
      next = body.subviews.first { $0 is CalendarDiaryButton && $0.tag == index } as? CalendarDiaryButton
    }
    guard next !== hoveredDiary else { return }
    hoveredDiary?.hoveringDay = false
    next?.hoveringDay = true
    hoveredDiary = next
  }
  private var spareCards: [CalendarEventView] = []
  private static let diaryIcon = NSImage(systemSymbolName: "pencil",accessibilityDescription: nil)?
    .withSymbolConfiguration(.init(pointSize: 11,weight: .medium))
  private var eventIcons: [Bool:NSImage] = [:]
  private let dayInset: CGFloat = 33
  private let eventStep: CGFloat = 23
  private(set) var overflowPopup: NSPopover?
  private(set) var previewSchedule: TodoSchedule?
  private var previewItem: WorkspaceTodo?, previewAction: CalendarDragAction?
  private var month: Bool { calendar?.period.mode == .month }
  private var cols: Int { calendar?.period.mode == .day ? 1 : 7 }
  private var axis: CGFloat { month ? 0 : 46 }
  private var col: CGFloat { max(1,(bounds.width-axis)/CGFloat(cols)) }
  private let slot: CGFloat = 26
  private var heading: CGFloat { month ? 35 : cols == 1 ? 48 : 62 }
  private var monthRow: CGFloat = 128
  override var isFlipped: Bool { true }
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 10
    layer?.masksToBounds = true
    layer?.borderWidth = 0.75
    header.grid = self; header.header = true
    body.grid = self
    scroll.documentView = body
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.drawsBackground = false
    scroll.autohidesScrollers = true
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    addSubview(header)
    addSubview(scroll)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layout() {
    super.layout()
    if !dates.isEmpty && bounds.size != sizeAtLayout { reload(resetScroll: false) }
  }
  // Live settings preview only repaints mounted cards, leaving the viewport and selection intact.
  func refreshEventColors() {
    for surface in [body, header] {
      for case let card as CalendarEventView in surface.subviews { card.refreshColors() }
    }
    if overflowPopup?.isShown == true, let content = overflowPopup?.contentViewController?.view,
      let list = content.subviews.compactMap({ $0 as? NSScrollView }).first?.documentView {
      for case let card as CalendarEventView in list.subviews { card.refreshColors() }
    }
  }
  func updateClock() { body.needsDisplay = true; header.needsDisplay = true }
  func reload(resetScroll: Bool, anchor: (day: TodoDay, offset: CGFloat)? = nil) {
    guard !rebuilding, let calendar, bounds.width > 0, bounds.height > 0 else { return }
    rebuilding = true
    defer { rebuilding = false }
    layer?.borderColor = NativeTheme.color("text").withAlphaComponent(0.13).cgColor
    eventIcons.removeAll(keepingCapacity: true)
    sizeAtLayout = bounds.size
    scroll.calendar = calendar
    overflowPopup?.close()
    let position = viewportPosition
    monthRow = min(180, max(100, (window?.contentView?.bounds.height ?? 800) * 0.16))
    dates = (calendar.keyboardRange ?? calendar.period).days
    guard !dates.isEmpty else { return }
    makeSegments(calendar.items)
    let allDayHeight = CGFloat(min(5,allDayRows))*eventStep + 8
    let height = month ? heading : heading + allDayHeight + 4
    header.frame = .init(x: 0,y: 0,width: bounds.width,height: height)
    scroll.frame = .init(x: 0,y: height,width: bounds.width,height: max(0,bounds.height-height))
    body.frame = .init(x: 0,y: 0,width: scroll.contentSize.width,height: month ? CGFloat((dates.count+6)/7)*monthRow : 48*slot)
    mountedWeeks = 0..<0
    for surface in [body,header] {
      surface.subviews.forEach(recycle)
      surface.needsDisplay = true
    }
    if !month {
      for (i,day) in dates.enumerated() {
        addDiary(day, index: i, in: header, x: axis+(CGFloat(i)+1)*col-24, y: cols == 1 ? 14 : col < 82 ? 4 : 29)
      }
      drawDayEvents(rows: [0])
    }
    for segment in timed {
      let w = (col-3)/CGFloat(segment.lanes)
      let x = axis + CGFloat(segment.column)*col + CGFloat(segment.lane)*w + 3
      let height = max(13, CGFloat(segment.until-segment.from)/30*slot-2)
      addEvent(segment, in: body, frame: .init(x: x, y: CGFloat(segment.from)/30*slot,
        width: max(1,w-3), height: height), time: true)
    }
    if let anchor, month, let i = dates.firstIndex(of: anchor.day) {
      scrollTo(CGFloat(i/7)*monthRow + anchor.offset)
    } else if resetScroll {
      visibleMonth = month ? calendar.period.date : nil
      let pivot = calendar.keyboardRange?.date ?? calendar.period.date
      let i = dates.firstIndex(of: pivot.firstOfMonth()!) ?? 0
      let monthOffset = CGFloat(i/7)*monthRow + (calendar.keyboardRange == nil ? 0 : 1)
      scrollTo(month ? monthOffset : 6*2*slot+1)
    } else { scrollTo(position * rowUnit) }
    updateVisibleWeeks()
    if !month, let previewAction { preview(previewSchedule,item: previewItem,action: previewAction) }
    if let range = dateSelection.range { showSelection(range) }
  }
  func clearHighlight() {
    let surfaces = [body as NSView,header,overflowPopup?.contentViewController?.view].compactMap { $0 }
    func clear(_ view: NSView) {
      for child in view.subviews {
        if child is CalendarEventOutline { child.removeFromSuperview() }
        else if child is CalendarEventView { child.layer?.zPosition = 0 }
        else { clear(child) }
      }
    }
    for surface in surfaces { clear(surface); surface.needsDisplay = true }
  }
  func reveal(_ day: TodoDay, time: String?) {
    if month, let i = dates.firstIndex(of: day) { scrollTo(CGFloat(i/7)*monthRow) }
    else if !month, let time, let hour = Int(time.prefix(2)), let minute = Int(time.suffix(2)) {
      scrollTo(ceil(CGFloat(hour*60+minute)/30*slot)+1)
    }
  }
  var timeArea: NSView { body }
  func scrollTimeArea(_ key: UInt16) -> Bool {
    let visible = scroll.contentView.bounds.height
    let step = max(1,visible-20)
    switch key {
    case 115: scrollTo(0)
    case 119: scrollTo(body.bounds.height)
    case 116: scrollTo(scrollTop-step)
    case 121: scrollTo(scrollTop+step)
    case 125: scrollTo(scrollTop+40)
    case 126: scrollTo(scrollTop-40)
    default: return false
    }
    return true
  }
  var scrollTop: CGFloat { scroll.contentView.bounds.minY }
  // A month row scales with the window. Store its fractional week so resizing
  // or reopening the calendar keeps the same week at the top.
  private var rowUnit: CGFloat { month ? monthRow : 1 }
  var viewportPosition: CGFloat { scrollTop / rowUnit }
  func restore(position: CGFloat, visible: TodoDay?) {
    rebuilding = true
    scrollTo(position * rowUnit)
    updateVisibleWeeks()
    rebuilding = false
    if month, let visible {
      visibleMonth = visible
      calendar?.showVisibleMonth(visible)
      body.needsDisplay = true
      calendar?.remember(visible)
    }
  }
  private func scrollTo(_ y: CGFloat) {
    let clip = scroll.contentView
    clip.scroll(to: clip.constrainBoundsRect(.init(origin: .init(x: 0,y: y),size: clip.bounds.size)).origin)
    scroll.reflectScrolledClipView(clip)
  }
  var viewportCenterThursday: TodoDay? {
    guard month, !dates.isEmpty else { return nil }
    let row = Int(max(0,scroll.contentView.bounds.midY)/monthRow)
    return dates[min(dates.count-1,row*7+3)]
  }
  @objc private func scrolled() {
    guard !rebuilding, month else { return }
    defer {
      updateVisibleWeeks()
      if let window { hoverDay(at: body.convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }
    guard let calendar, calendar.keyboardRange == nil, dates.count >= 7, window != nil,
      let mid = viewportCenterThursday else { return }
    let clip = scroll.contentView.bounds
    if visibleMonth?.month != mid.month || visibleMonth?.year != mid.year {
      calendar.showVisibleMonth(mid)
      body.needsDisplay = true
      calendar.remember(mid)
    }
    visibleMonth = mid
    guard clip.minY < 8 || clip.maxY >= body.bounds.maxY-8 else { return }
    let firstIndex = min(dates.count-1,Int(max(0,clip.minY)/monthRow)*7)
    let anchor = dates[firstIndex], offset = clip.minY - CGFloat(firstIndex/7)*monthRow
    guard mid.month != calendar.period.date.month || mid.year != calendar.period.date.year else { return }
    calendar.period.date = mid
    // Resolve the new scroll position before creating any week controls.
    reload(resetScroll: false,anchor: (anchor,offset))
  }
  private func recycle(_ view: NSView) {
    if let button = view as? CalendarDiaryButton {
      if hoveredDiary === button { hoverDay(at: nil) }
      spareDiaryButtons.append(button)
    }
    if let card = view as? CalendarEventView, spareCards.count < 96,
       calendar?.drag.dragging != true {
      spareCards.append(card)
    }
    view.removeFromSuperview()
  }

  // Retain the continuous seven-month date model for navigation, but only
  // attach controls for visible weeks and a buffer week above and below.
  private func updateVisibleWeeks() {
    guard month, !dates.isEmpty else { return }
    let clip = scroll.contentView.bounds
    let total = (dates.count+6)/7
    let first = max(0, min(total, Int(clip.minY/monthRow)-1))
    let end = min(total, max(first, Int(ceil(clip.maxY/monthRow))+1))
    let next = first..<end
    guard next != mountedWeeks else { return }
    let added = Set(next).subtracting(mountedWeeks)
    mountedWeeks = next
    for view in body.subviews where !(view is CalendarDragPreview) {
      if !next.contains(Int(view.frame.midY/monthRow)) { recycle(view) }
    }
    guard !added.isEmpty else { return }
    for row in added.sorted() {
      for i in (row*7)..<min(row*7+7,dates.count) {
        addDiary(dates[i], index: i, in: body, x: CGFloat(i%7+1)*col-26, y: CGFloat(row)*monthRow+6)
      }
    }
    drawDayEvents(rows: added)
    if let previewAction { preview(previewSchedule,item: previewItem,action: previewAction) }
  }

  private func drawDayEvents(rows: Set<Int>) {
    let capacity = month ? max(1,Int((monthRow-dayInset)/eventStep)) : 5
    let segments = labels.filter { rows.contains($0.row) }
    var entries = Array(repeating: [CalendarSegment](),count: dates.count)
    var overflow = Set<Int>()
    for s in segments {
      let start = s.row*cols+s.column
      for i in start..<(start+s.span) {
        entries[i].append(s)
        if s.lane >= capacity { overflow.insert(i) }
      }
    }
    func visible(_ s: CalendarSegment, _ column: Int) -> Bool {
      s.lane < capacity - (overflow.contains(s.row*cols+column) ? 1 : 0)
    }
    for s in segments {
      let limit = s.column+s.span
      var i = s.column
      while i < limit {
        if !visible(s,i) { i += 1; continue }
        let start = i
        repeat { i += 1 } while i < limit && visible(s,i)
        let y = month ? CGFloat(s.row)*monthRow+dayInset : heading+5
        // A timed task can use a second line when the next lane is vacant
        // across its entire span. Never displace another task or a "more" link.
        let twoLines = month && s.item.entry.schedule?.allDay == false && s.lane+1 < capacity
          && (start..<i).allSatisfy { column in
            let index = s.row*cols + column
            return !overflow.contains(index) && !entries[index].contains { $0.lane == s.lane+1 }
          }
        var segment = s
        segment.column = start
        segment.span = i-start
        addEvent(segment, in: month ? body : header, frame: .init(x: axis+CGFloat(start)*col+3,
          y: y+CGFloat(s.lane)*eventStep, width: max(1,CGFloat(i-start)*col-6),
          height: (twoLines ? 2 : 1)*eventStep-2), time: false)
      }
    }
    for i in overflow.sorted() {
      let hidden = entries[i].filter { !visible($0,i%cols) }
      guard !hidden.isEmpty else { continue }
      let more = BorderlessButton(title: NativeLanguage.current == "en" ? "+\(hidden.count) more" : "另外 \(hidden.count) 个",target: self,action: #selector(showOverflow(_:)))
      more.setAccessibilityLabel(CalendarPeriod.dateTitle(dates[i]) + " · " + more.title)
      more.tag = i
      more.isBordered = false
      more.wantsLayer = true
      more.layer?.cornerRadius = 5
      more.layer?.backgroundColor = NativeTheme.color("accent").withAlphaComponent(0.09).cgColor
      more.attributedTitle = NSAttributedString(string: col < 74 ? "+\(hidden.count)" : more.title,
        attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
          .foregroundColor: NativeTheme.readableInk(NativeTheme.color("accent-strong"), on: NativeTheme.color("editor-bg-start"))])
      let startY = month ? CGFloat(i/cols)*monthRow+dayInset : heading+5
      more.frame = .init(x: axis+CGFloat(i%cols)*col+3, y: startY+CGFloat(capacity-1)*eventStep, width: col-6, height: eventStep-2)
      (month ? body : header).addSubview(more)
    }
  }
  @objc private func showOverflow(_ button: NSButton) {
    let i = button.tag
    guard dates.indices.contains(i) else { return }
    overflowPopup?.close()
    let items = labels.filter { $0.row == i/cols && ($0.column..<($0.column+$0.span)).contains(i%cols) }
    let list = FlippedView()
    let width: CGFloat = 284
    var y: CGFloat = 0
    for item in items {
      let rowHeight: CGFloat = item.item.entry.schedule?.allDay == true ? 26 : 44
      addEvent(item, in: list, frame: .init(x: 10, y: y, width: width-20, height: rowHeight),
        time: false, popupDay: dates[i])
      y += rowHeight + 4
    }
    list.frame.size = .init(width: width, height: y+6)
    let content = FlippedView(), scroll = NSScrollView()
    let h = min(300,list.frame.height), day = dates[i]
    content.frame.size = .init(width: width, height: h+40)
    content.wantsLayer = true
    content.layer?.backgroundColor = NativeTheme.color("editor-bg-start").cgColor
    let heading = NSTextField(labelWithString: CalendarPeriod.dateTitle(day))
    heading.font = .systemFont(ofSize: 13, weight: .semibold)
    heading.textColor = NativeTheme.color("text")
    heading.frame = .init(x: 10, y: 10, width: width-52, height: 21)
    content.addSubview(heading)
    let close = BorderlessButton(title: "", target: self, action: #selector(closeOverflow))
    close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: NativeLanguage.text("关闭"))
    close.contentTintColor = NativeTheme.color("text-muted")
    close.isBordered = false
    close.setAccessibilityLabel(NativeLanguage.text("关闭"))
    close.frame = .init(x: width-33, y: 7, width: 25, height: 25)
    content.addSubview(close)
    scroll.drawsBackground = false
    scroll.frame = .init(x: 0, y: 40, width: width, height: h)
    scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay
    scroll.documentView = list; content.addSubview(scroll)
    let controller = NSViewController(); controller.view = content
    let popup = NSPopover(); popup.contentViewController = controller; popup.behavior = .transient
    overflowPopup = popup
    popup.show(relativeTo: button.bounds,of: button,preferredEdge: .maxY)
  }
  @objc private func closeOverflow() { overflowPopup?.close() }
  private func makeSegments(_ items: [WorkspaceTodo]) {
    labels = []; timed = []; allDayRows = 1
    let first = dates.first!.ordinal, firstKey = dates.first!.key, lastKey = dates.last!.key
    for item in items {
      guard let s = item.entry.schedule, s.start <= lastKey, s.end >= firstKey,
        let start = TodoDay(s.start), let end = TodoDay(s.end) else { continue }
      func minutes(_ time: String) -> Int { (Int(time.prefix(2)) ?? 0)*60 + (Int(time.suffix(2)) ?? 0) }
      let last = end.ordinal-first - (!s.allDay && s.endTime == "00:00" && start != end ? 1 : 0)
      var i = max(0,start.ordinal-first)
      let limit = min(dates.count-1,last)
      while i <= limit {
        if month || s.allDay {
          let span = min(cols-i%cols,limit-i+1)
          let from = s.allDay ? -1 : dates[i] == start ? minutes(s.startTime) : 0
          labels.append(.init(item: item, column: i%cols, span: span, row: i/cols, from: from))
          i += span
        } else {
          timed.append(.init(item: item,column: i,from: dates[i] == start ? minutes(s.startTime) : 0,
            until: dates[i] == end ? minutes(s.endTime) : 1440))
          i += 1
        }
      }
    }
    // Keep multi-day spans together, then show same-day tasks in time order.
    labels.sort {
      ($0.row, $0.column, -$0.span, $0.from, $0.item.entry.text) <
        ($1.row, $1.column, -$1.span, $1.from, $1.item.entry.text)
    }
    var lanes: [Int] = []
    for i in labels.indices {
      let seg = labels[i]
      if i > 0 && seg.row != labels[i-1].row { lanes.removeAll(keepingCapacity: true) }
      let lane = lanes.firstIndex { $0 <= seg.column } ?? lanes.count
      if lane == lanes.count { lanes.append(0) }
      lanes[lane] = seg.column+seg.span
      labels[i].lane = lane
      allDayRows = max(allDayRows,lanes.count)
    }
    timed.sort { ($0.column,$0.from,-$0.until) < ($1.column,$1.from,-$1.until) }
    var groupStart = 0, ends = [Int]()
    for i in timed.indices {
      let seg = timed[i]
      if i > groupStart && (timed[i-1].column != seg.column || ends.allSatisfy({ $0 <= seg.from })) {
        for j in groupStart..<i { timed[j].lanes = ends.count }
        groupStart = i; ends = []
      }
      let lane = ends.firstIndex { $0 <= seg.from } ?? ends.count
      if lane == ends.count { ends.append(0) }
      ends[lane] = seg.until
      timed[i].lane = lane
    }
    for j in groupStart..<timed.count { timed[j].lanes = ends.count }
  }
  private func addDiary(_ day: TodoDay, index: Int, in view: NSView, x: CGFloat, y: CGFloat) {
    guard let calendar else { return }
    let b = spareDiaryButtons.popLast() ?? CalendarDiaryButton()
    let exists = calendar.diaryDays.contains(day.key)
    b.tag = index
    b.revealOnHover = month && !exists
    b.needsDisplay = true
    if b.image == nil {
      b.isBordered = false
      b.title = ""
      b.imagePosition = .imageOnly
      b.image = Self.diaryIcon
      b.wantsLayer = true
      b.layer?.cornerRadius = 5
    }
    b.contentTintColor = NativeTheme.color(exists || month ? "accent-strong" : "text-muted")
      .withAlphaComponent(exists || month ? 1 : 0.55)
    b.layer?.backgroundColor = exists ? NativeTheme.color("accent").withAlphaComponent(0.16).cgColor : nil
    b.frame = .init(x: x,y: y,width: 21,height: 20)
    b.toolTip = NativeLanguage.text(exists ? "双击打开日记" : "双击新建日记")
    b.setAccessibilityLabel(day.key + " · " + b.toolTip!)
    b.openDiary = { [weak calendar] in calendar?.openDiary(day) }
    b.dateMenu = { [weak calendar] in calendar?.dayMenu(day) }
    view.addSubview(b)
  }
  private func addEvent(_ s: CalendarSegment, in parent: NSView, frame: NSRect, time: Bool, popupDay: TodoDay? = nil) {
    guard let calendar else { return }
    let v = spareCards.popLast() ?? CalendarEventView(frame: frame)
    v.frame = frame
    v.alphaValue = 1
    v.layer?.zPosition = 0
    v.popupDay = popupDay
    let schedule = s.item.entry.schedule!
    let first = dates[s.row*cols+s.column], last = dates[s.row*cols+s.column+s.span-1]
    let endDay = TodoDay(schedule.end)!
    let lastShown = !schedule.allDay && schedule.endTime == "00:00" ? endDay.adding(days: -1) : endDay
    v.vertical = time
    v.resizeStart = popupDay == nil && (time || schedule.allDay) && first.key == schedule.start
    v.resizeEnd = popupDay == nil && (time || schedule.allDay) && last == lastShown
    v.item = s.item
    v.calendar = calendar
    let diary = calendar.app.isWorkspaceDiary(s.item.url) && DocumentTodo.isDatedDiary(s.item.url)
    if eventIcons[diary] == nil {
      eventIcons[diary] = NSImage(systemSymbolName: diary ? "pencil" : "doc.text",accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(paletteColors: [NativeTheme.color("text-muted")]))
    }
    func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", (minutes/60)%24,minutes%60) }
    let stamp: String
    if time { stamp = clock(s.from) + " – " + clock(s.until) }
    else if month && !schedule.allDay {
      stamp = schedule.startTime + " – " + schedule.endTime
    } else { stamp = "" }
    v.configure(time: stamp,diary: diary,icon: eventIcons[diary])
    parent.addSubview(v)
    if !(parent is CalendarDragPreview), let match = calendar.located?.todo, match.path == s.item.key.path,
      match.id.isEmpty ? match.index == s.item.key.index : match.id == s.item.key.id {
      let ring = CalendarEventOutline(around: frame)
      parent.addSubview(ring)
      v.layer?.zPosition = 1
      ring.layer?.zPosition = 2
    }
  }
  fileprivate func drawGrid(in view: NSView, header: Bool, dirty: NSRect) {
    guard let calendar, !dates.isEmpty else { return }
    let bg = NativeTheme.color("editor-bg-start")
    let ink = NativeTheme.color("text")
    let muted = NativeTheme.readableInk(NativeTheme.color("text-muted"),on: bg,minimum: 5.5)
    let accent = NativeTheme.color("accent-strong")
    let dark = NativeTheme.current.isDark
    let line = ink.withAlphaComponent(dark ? 0.16 : 0.14)
    let accentInk = NativeTheme.readableInk(dark ? NativeTheme.color("accent") : accent, on: bg)
    let stroke = 1 / (view.window?.backingScaleFactor ?? 1)
    let now = calendar.app.dateTodoClock(), today = TodoDay(local: now)
    bg.setFill()
    dirty.fill()
    if header {
      ink.withAlphaComponent(dark ? 0.04 : 0.02).setFill()
      NSRect(x: 0,y: 0,width: bounds.width,height: heading).fill()
    }
    func rule(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
      line.setFill()
      NSRect(x: round(x),y: round(y),width: w,height: h).fill()
    }
    func text(_ value: String, _ centerX: CGFloat, _ centerY: CGFloat, size: CGFloat,
      weight: NSFont.Weight = .medium, color: NSColor) {
      let str = NSAttributedString(string: value,attributes: [.font:NSFont.monospacedDigitSystemFont(ofSize: size,weight: weight),.foregroundColor:color])
      let size = str.size()
      str.draw(at: NSPoint(x: round(centerX-size.width/2),y: round(centerY-size.height/2)))
    }
    func number(_ day: TodoDay, _ cx: CGFloat, _ cy: CGFloat, ink: NSColor) {
      if day == today {
        accent.setFill()
        let r: CGFloat = month ? 12 : 15
        NSBezierPath(ovalIn: NSRect(x: cx-r,y: cy-r,width: 2*r,height: 2*r)).fill()
      }
      text(String(day.day),cx,cy,size: month ? 13 : 17,weight: .semibold,
        color: day == today ? NativeTheme.contrastingInk(for: accent) : ink)
    }
    let first = month && !header ? min(dates.count, max(0,Int(dirty.minY/monthRow)*cols)) : 0
    let end = min(dates.count, month && !header ? max(first,Int(ceil(dirty.maxY/monthRow))*cols) : cols)
    let weekdays = CalendarPeriod.weekdays
    let displayed = visibleMonth ?? calendar.period.date
    for i in first..<end {
      let day = dates[i]
      let x = axis+CGFloat(i%cols)*col, y = month ? CGFloat(i/cols)*monthRow : 0
      let cell = NSRect(x: x,y: y,width: col,height: header || !month ? view.bounds.height : monthRow)
      guard cell.intersects(dirty) else { continue }
      NSGraphicsContext.saveGraphicsState()
      cell.clip()
      defer { NSGraphicsContext.restoreGraphicsState() }
      let weekend = day.weekday == 0 || day.weekday == 6
      let outside = month && !header && (day.month != displayed.month || day.year != displayed.year)
      if outside || weekend {
        ink.withAlphaComponent(outside ? 0.04 : dark ? 0.028 : 0.018).setFill()
        cell.fill()
      }
      if day == today && (!month || !header) {
        accent.withAlphaComponent(header ? 0.09 : cols == 1 ? 0.012 : 0.047).setFill()
        cell.fill()
      }
      if calendar.located?.day == day && (!header || !month) {
        accent.withAlphaComponent(header ? 0.24 : 0.16).setFill()
        cell.fill()
        accent.setStroke()
        let outline = NSBezierPath(rect: cell.insetBy(dx: 1,dy: 1))
        outline.lineWidth = 2
        outline.stroke()
      }
      if header {
        let weekday = weekdays[day.weekday]
        if month {
          text(weekday, cell.midX, heading/2, size: 12, weight: .semibold, color: weekend ? muted : ink)
        } else if cols == 1 {
          number(day, cell.midX-20, heading/2, ink: ink)
          text(weekday, cell.midX+17, heading/2, size: 13, color: day == today ? accentInk : muted)
        } else {
          let compact = col < 82
          text(weekday, cell.midX - (compact ? 9 : 0), 14, size: 11.5,
            weight: day == today ? .semibold : .medium, color: day == today ? accentInk : muted)
          number(day, cell.midX, 40, ink: weekend ? muted : ink)
        }
      } else if month {
        if day.day == 1 && col < 78 && day != today {
          text("\(day.month)/1", x+17, y+16, size: 11, weight: .semibold, color: accentInk)
        } else {
          number(day, x+17, y+16, ink: outside ? muted : ink)
          if day.day == 1 && col >= 78 {
            let title = NativeLanguage.current == "en" ? String(CalendarPeriod.months[day.month-1].prefix(3)) : "\(day.month)月"
            text(title, x+43, y+16, size: 11, weight: .semibold, color: accentInk)
          }
        }
        rule(x, y, ceil(col), stroke)
      }
    }
    for i in (month ? 1 : 0)..<cols { rule(axis+CGFloat(i)*col, 0, stroke, view.bounds.height) }
    if header {
      rule(0, view.bounds.height-1, view.bounds.width, 1)
      if !month {
        rule(0, heading-1, view.bounds.width, stroke)
        text(NativeLanguage.text("全天"), axis/2, (view.bounds.height+heading)/2, size: 11, color: muted)
        if cols == 7, dates.indices.contains(3) {
          // The Thursday of a Monday-based week determines its ISO week year.
          let thursday = dates[3]
          if let jan = TodoDay(year: thursday.year, month: 1, day: 1) {
            let week = (thursday.ordinal - jan.ordinal) / 7 + 1
            text(String(format: "W%02d", week), axis/2, heading/2, size: 11, weight: .semibold, color: muted)
          }
        }
      }
    } else if !month {
      let parts = Calendar.current.dateComponents([.hour,.minute], from: now)
      let minute = (parts.hour ?? 0)*60 + (parts.minute ?? 0)
      let nowY = CGFloat(minute)/30*slot
      let current = dates.firstIndex(of: today)
      for i in 0..<48 {
        let y = CGFloat(i)*slot
        guard y+18 >= dirty.minY, y-10 <= dirty.maxY else { continue }
        if i.isMultiple(of: 2) {
          rule(axis, y, view.bounds.width-axis, stroke)
          if current == nil || abs(nowY - (y+9)) > 17 {
            text(String(format:"%02d:00", i/2), axis/2, y+9, size: 11, color: muted)
          }
        } else {
          let half = NSBezierPath()
          half.move(to: .init(x: axis, y: y + stroke/2))
          half.line(to: .init(x: view.bounds.maxX, y: y + stroke/2))
          half.lineWidth = stroke
          half.setLineDash([3, 3], count: 2, phase: 0)
          ink.withAlphaComponent(dark ? 0.1 : 0.09).setStroke()
          half.stroke()
        }
      }
      if let i = current {
        let x = axis+CGFloat(i)*col
        let marker = NativeTheme.color("danger")
        let labelY = min(view.bounds.height-10, max(10, nowY))
        marker.setFill()
        NSRect(x: x, y: nowY, width: col, height: 1.5).fill()
        NSBezierPath(ovalIn: .init(x: x-3, y: nowY-2.25, width: 6, height: 6)).fill()
        marker.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: .init(x: 3, y: labelY-9, width: axis-7, height: 18), xRadius: 5, yRadius: 5).fill()
        text(String(format: "%02d:%02d", minute/60, minute%60), axis/2, labelY, size: 10.5, weight: .semibold,
          color: NativeTheme.readableInk(marker, on: NativeTheme.composite(marker.withAlphaComponent(0.14), over: bg)))
      }
    }
  }
  func dropCell(at windowPoint: NSPoint) -> CalendarDropCell? {
    let point = convert(windowPoint,from: nil)
    guard bounds.contains(point), point.x >= axis, !dates.isEmpty else { return nil }
    let column = Int((point.x-axis)/col)
    guard column < cols else { return nil }
    if header.frame.contains(point) {
      guard !month, point.y >= heading, column < dates.count else { return nil }
      return .init(day: dates[column],minute: nil)
    }
    let p = body.convert(windowPoint,from: nil)
    guard scroll.frame.contains(point), body.bounds.contains(p) else { return nil }
    let index = column + (month ? Int(p.y/monthRow)*cols : 0)
    guard dates.indices.contains(index) else { return nil }
    return .init(day: dates[index],minute: month ? nil : min(1425,Int(p.y/slot*2)*15))
  }

  func moveHitOffset(at point: NSPoint,source: NSView) -> NSPoint {
    // FullCalendar centers the grabbed part of a card inside the initial hit
    // rectangle. A timed hit spans the whole half-hour row, even on 15-minute snaps.
    guard source.window === window, let hit = dropCell(at: point), let i = dates.firstIndex(of: hit.day) else { return .zero }
    let surface: NSView, rect: NSRect
    let x = axis + CGFloat(i%cols)*col
    if let minute = hit.minute {
      surface = body
      rect = .init(x: x,y: CGFloat(minute/30)*slot,width: col,height: slot)
    } else if month {
      surface = body
      rect = .init(x: x,y: CGFloat(i/cols)*monthRow,width: col,height: monthRow)
    } else {
      surface = header
      rect = .init(x: x,y: heading,width: col,height: header.bounds.height-heading-4)
    }
    let slice = surface.convert(rect,to: nil).intersection(source.convert(source.bounds,to: nil))
    guard !slice.isEmpty else { return .zero }
    return .init(x: slice.midX-point.x,y: slice.midY-point.y)
  }

  func scrollDuringDrag(at point: NSPoint, movedUp: Bool, movedDown: Bool, elapsed: TimeInterval) -> Bool {
    let p = scroll.convert(point,from: nil)
    guard scroll.bounds.contains(p) else { return false }
    let top = scroll.isFlipped ? p.y : scroll.bounds.height-p.y
    let bottom = scroll.bounds.height-top
    let distance: CGFloat, direction: CGFloat
    if movedUp && top < 50 { distance = top; direction = -1 }
    else if movedDown && bottom < 50 { distance = bottom; direction = 1 }
    else { return false }
    let proximity = 1-distance/50
    let delta = direction*proximity*proximity*300*elapsed
    let old = scrollTop
    if delta != 0 { scrollTo(old+delta) }
    return old != scrollTop
  }

  func preview(_ schedule: TodoSchedule?, item: WorkspaceTodo?, action: CalendarDragAction?) {
    previewSchedule = schedule; previewItem = item; previewAction = action
    for surface in [header,body] {
      for view in surface.subviews {
        if view is CalendarDragPreview && !(view is CalendarSelectionFill) { view.removeFromSuperview() }
        else if let card = view as? CalendarEventView {
          let hideSource = action == .move || ((action == .start || action == .end) && schedule != nil)
          card.alphaValue = hideSource && item?.key == card.item.key ? 0 : 1
        }
      }
    }
    guard let schedule, var proposed = item, let action else { return }
    if action == .receive, schedule.allDay, (proposed.entry.schedule?.externalDragMinutes ?? 60) < 1440 { return }
    proposed.entry.schedule = schedule
    let byDay = month || schedule.allDay
    let surface = month || !schedule.allDay ? body : header
    func overlay(_ rect: NSRect) -> CalendarDragPreview {
      let view = CalendarDragPreview(frame: rect)
      view.wantsLayer = true; view.layer?.zPosition = 4
      surface.addSubview(view)
      return view
    }
    var i = 0
    while i < dates.count {
      let day = dates[i]
      guard day.key >= schedule.start, day.key <= schedule.end,
        schedule.allDay || day.key != schedule.end || schedule.endTime != "00:00" else { i += 1; continue }
      var segment = CalendarSegment(item: proposed,column: i%cols,row: i/cols)
      let x = axis+CGFloat(segment.column)*col
      let rect: NSRect
      if byDay {
        while segment.column+segment.span < cols && i+segment.span < dates.count {
          let next = dates[i+segment.span].key
          if next > schedule.end || (next == schedule.end && !schedule.allDay && schedule.endTime == "00:00") { break }
          segment.span += 1
        }
        let y = month ? CGFloat(segment.row)*monthRow : heading
        addFill(CalendarDragPreview(frame: dayFillRect(first: i,span: segment.span)),in: surface)
        guard action == .start || action == .end else { i += segment.span; continue }
        let lane = labels.first { $0.item.key == proposed.key && $0.row == segment.row }?.lane ?? 0
        rect = .init(x: x+3,y: y+(month ? dayInset : 5)+CGFloat(lane)*eventStep,width: CGFloat(segment.span)*col-6,height: eventStep-2)
      } else {
        segment.from = day.key == schedule.start ? TodoSchedule.calendarMinute(schedule.startTime) : 0
        segment.until = day.key == schedule.end ? TodoSchedule.calendarMinute(schedule.endTime) : 1440
        rect = .init(x: x+1,y: CGFloat(segment.from)/30*slot,width: col-4,height: max(14,CGFloat(segment.until-segment.from)/30*slot-1))
      }
      let mirror = overlay(rect)
      mirror.alphaValue = action == .move || action == .receive ? 0.75 : 1
      addEvent(segment,in: mirror,frame: mirror.bounds,time: !byDay)
      i += segment.span
    }
  }
  func dayMenu(at point: NSPoint, header: Bool) -> NSMenu? {
    guard !dates.isEmpty, point.x >= axis, point.x < bounds.width, point.y >= 0, !(month && header) else { return nil }
    let column = Int((point.x-axis)/col)
    guard column < cols else { return nil }
    let index = column + (month ? Int(point.y/monthRow)*cols : 0)
    guard dates.indices.contains(index) else { return nil }
    return calendar?.dayMenu(dates[index])
  }
  private func dayFillRect(first: Int,span: Int) -> NSRect {
    let x = axis+CGFloat(first%cols)*col
    let y = month ? CGFloat(first/cols)*monthRow : heading
    let height = month ? monthRow - 1 : header.bounds.height-heading-4
    return .init(x: x+0.5,y: y+0.5,width: CGFloat(span)*col-1,height: height)
  }

  private func addFill(_ fill: NSView,in surface: NSView) {
    fill.wantsLayer = true
    fill.layer?.backgroundColor = NativeTheme.color("accent").withAlphaComponent(0.21).cgColor
    surface.addSubview(fill,positioned: .below,relativeTo: nil)
  }

  func showSelection(_ range: CalendarCellRange?) {
    for surface in [header,body] {
      surface.subviews.compactMap { $0 as? CalendarSelectionFill }.forEach { $0.removeFromSuperview() }
    }
    guard let range else { return }
    guard let first = dates.first else { return }
    var i = max(0, range.first.day.ordinal - first.ordinal)
    let stop = min(dates.count,range.last.day.ordinal - first.ordinal + 1)
    while i < stop {
      let day = dates[i]
      if let a = range.first.minute, let b = range.last.minute {
        let start = day == range.first.day ? a : 0, end = day == range.last.day ? b+15 : 1440
        let rect = NSRect(x: axis+CGFloat(i)*col+0.5,y: CGFloat(start)/30*slot,width: col-1,height: max(15,CGFloat(end-start)/30*slot))
        addFill(CalendarSelectionFill(frame: rect),in: body)
        i += 1
      } else {
        let span = min(cols-i%cols,stop-i)
        addFill(CalendarSelectionFill(frame: dayFillRect(first: i,span: span)),in: month ? body : header)
        i += span
      }
    }
  }
}
