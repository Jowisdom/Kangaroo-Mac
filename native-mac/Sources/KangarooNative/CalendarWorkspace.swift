import AppKit
import KangarooCore

extension NativeApp {
  @objc func toggleCalendarWorkspace() {
    if let calendarWorkspace { calendarWorkspace.close(); return }
    guard workspace != nil else { show(BundleFailure("请先打开工作空间文件夹。")); return }
    endWritingFocus()
    documentFind.dismiss()
    formatPopover?.close()
    focused?.unmarkText()
    let calendar = CalendarWorkspace(self)
    calendarWorkspace = calendar
    calendar.open()
  }
}

private final class CalendarToolbarButton: PopoverActionButton {
  enum Style { case icon(String), today, period, mode, reminders, background, create }
  var style: Style = .mode
  override var acceptsFirstResponder: Bool { isEnabled }
  private var badge: String { title.filter(\.isNumber) }
  private var newLabel: String { NativeLanguage.text("新建") }
  func width(compact: Bool) -> CGFloat {
    let face = font ?? NSFont.systemFont(ofSize: 13)
    let width = ceil((title as NSString).size(withAttributes: [.font: face]).width)
    switch style {
    case .icon: return 30
    case .create: return compact ? 32 : ceil((newLabel as NSString).size(withAttributes: [.font: face]).width) + 41
    case .reminders: return badge.isEmpty ? 30 : 42 + CGFloat(badge.count) * 7
    case .period: return width + 34
    case .mode: return max(38, width + 16)
    case .background: return compact ? 30 : width + 26
    case .today: return width + 22
    }
  }

  private var keyboardFocus = false
  override func becomeFirstResponder() -> Bool {
    keyboardFocus = window?.currentEvent?.type == .keyDown
    return super.becomeFirstResponder()
  }
  override func mouseDown(with event: NSEvent) {
    keyboardFocus = false
    super.mouseDown(with: event)
  }
  override func draw(_ dirtyRect: NSRect) {
    let active = state == .on
    let accent = NativeTheme.color("accent-strong")
    let text = NativeTheme.color("text")
    let muted = NativeTheme.readableInk(NativeTheme.color("text-muted"),on: NativeTheme.color("editor-bg-start"))
    let shape = NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7)
    let highlight = (hovered && isEnabled) || isHighlighted
    if highlight { accent.withAlphaComponent(isHighlighted ? 0.2 : 0.1).setFill(); shape.fill() }
    func symbol(_ name: String, _ color: NSColor, size: CGFloat = 13, x: CGFloat? = nil) {
      guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: .semibold))?
        .withSymbolConfiguration(.init(paletteColors: [color])) else { return }
      let point = NSPoint(x: round((x ?? bounds.midX)-image.size.width/2), y: round(bounds.midY-image.size.height/2))
      image.draw(in: .init(origin: point, size: image.size), from: .zero, operation: .sourceOver,
        fraction: 1, respectFlipped: true, hints: nil)
    }
    func label(_ value: String, _ color: NSColor, x: CGFloat? = nil, face: NSFont? = nil) {
      let string = NSAttributedString(string: value, attributes: [.font:face ?? font ?? .systemFont(ofSize: 13),.foregroundColor:color])
      string.draw(at: .init(x: round((x ?? bounds.midX)-string.size().width/2),y: round(bounds.midY-string.size().height/2)))
    }
    switch style {
    case .create:
      accent.withAlphaComponent(highlight ? 0.83 : 1).setFill()
      shape.fill()
      let onAccent = NativeTheme.contrastingInk(for: accent)
      symbol("plus", onAccent, size: 13, x: bounds.width > 40 ? 17 : bounds.midX)
      if bounds.width > 40 { label(newLabel, onAccent, x: bounds.midX + 9) }
    case .icon(let name):
      symbol(name, highlight ? accent : text)
    case .today:
      let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
      text.withAlphaComponent(0.19).setStroke()
      border.stroke()
      label(title, text)
    case .period:
      label(title, text, x: bounds.midX - 9)
      symbol("chevron.down", muted, size: 10, x: bounds.maxX - 12)
    case .mode:
      if active {
        NSGradient(starting: NativeTheme.color("sidebar-tab-active-start"),
          ending: NativeTheme.color("sidebar-tab-active-end"))?.draw(in: shape, angle: 45)
      }
      label(title, active ? NativeTheme.calendarSelectionInk : text,
        face: .systemFont(ofSize: 13, weight: active ? .semibold : .medium))
    case .background:
      if bounds.width <= 30 {
        symbol(active ? "moon.fill" : "moon", active ? accent : muted)
      } else {
        (active ? accent : muted.withAlphaComponent(0.7)).setFill()
        NSBezierPath(ovalIn: NSRect(x: 7, y: bounds.midY-3, width: 6, height: 6)).fill()
        label(title, active ? text : muted, x: bounds.midX + 6)
      }
    case .reminders:
      symbol(badge.isEmpty ? "bell" : "bell.fill", badge.isEmpty ? text : accent, x: 15)
      if !badge.isEmpty {
        let rect = NSRect(x: 25, y: bounds.midY - 9, width: bounds.width - 30, height: 18)
        accent.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9).fill()
        label(badge, NativeTheme.contrastingInk(for: accent), x: rect.midX,
          face: .monospacedDigitSystemFont(ofSize: 11, weight: .semibold))
      }
    }
    if keyboardFocus && window?.firstResponder === self {
      if case .create = style { NativeTheme.contrastingInk(for: accent).setStroke() }
      else { accent.setStroke() }
      let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1,dy: 1), xRadius: 6, yRadius: 6)
      ring.lineWidth = 1.5
      ring.stroke()
    }
  }
}

final class CalendarWorkspace: NSView {
  static let preference = "kangaroo.calendar.view.v1"
  unowned let app: NativeApp
  private let leftVisible: Bool, previousDetail: DetailPanel?, lastDetail: DetailPanel
  private let todoSettings: [String: Any]
  private static let settings = ["todo.view","todo.dateFilter","todo.sortByStatus","todo.hideCompleted"]
  private weak var previousResponder: NSResponder?
  private let toolbarScroll = NSScrollView(), toolbar = FlippedView()
  private let modeTrack = NSView(), actionDivider = NSView()
  private var toolbarButtons: [(button: CalendarToolbarButton, title: String, hint: String)] = []
  let grid = CalendarGrid()
  lazy var drag = CalendarDragController(self)
  private var jump: NSPopover?, monthField = NSPopUpButton(), yearField = NSTextField()
  private var monitor: Any?, clockTimer: Timer?
  private(set) weak var reminderButton: NSButton?
  private weak var backgroundButton: NSButton?
  private weak var armedToolbarButton: NSButton?
  private weak var undoButton: NSButton?
  private var undoing = false
  private(set) var located: (day: TodoDay, todo: WorkspaceTodo.Key)?
  private var locateTimer: Timer?
  private(set) var keyboardRange: CalendarPeriod?
  var period: CalendarPeriod
  private(set) var titleButton: NSButton!
  var items: [WorkspaceTodo] = []
  var diaryDays = Set<String>()
  private var modeButtons: [NSButton] = []
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  init(_ app: NativeApp) {
    self.app = app
    previousResponder = app.window.firstResponder
    leftVisible = app.workspacePane.superview != nil
    previousDetail = app.visibleDetailPanel
    lastDetail = app.lastDetailPanel
    todoSettings = Self.settings.reduce(into: [:]) { $0[$1] = app.todoPreferences.object(forKey: $1) }
    let stored = app.todoPreferences.dictionary(forKey: Self.preference)
    period = app.lastCalendarViewport?.period ?? CalendarPeriod(date: TodoDay(stored?["date"] as? String ?? "") ?? TodoDay(local: app.dateTodoClock()),
      mode: CalendarMode(rawValue: stored?["view"] as? String ?? "") ?? .week)
    super.init(frame: .zero)
    grid.calendar = self
    setAccessibilityRole(.group)
    setAccessibilityLabel(NativeLanguage.text("日历"))
  }
  required init?(coder: NSCoder) { fatalError() }
  func open() {
    guard let host = app.editorScroll.superview else { return }
    if leftVisible {
      app.workspacePaneWidth = app.workspacePane.frame.width
      app.documentSplit.hideWorkspace()
    }
    app.calendarNavigationExpanded = true
    app.navigationVisibilityChanged = true
    app.updateNavigationButtons()
    app.editorTopBar?.isHidden = true
    app.todoPreferences.set("date", forKey: "todo.view")
    app.todoPreferences.set("today", forKey: "todo.dateFilter")
    // Opening the detail pane already refreshes both views from one snapshot.
    if app.todoPane.superview == nil { app.toggleDetailPanel(.todo,persist:false) }
    else { app.refreshDocumentTodos() }
    app.documentSplit.layoutPanes()
    frame = host.bounds
    autoresizingMask = [.width,.height]
    host.addSubview(self, positioned: .above, relativeTo: nil)
    wantsLayer = true
    layer?.backgroundColor = NativeTheme.color("editor-bg-start").cgColor
    toolbarScroll.drawsBackground = false
    toolbarScroll.documentView = toolbar
    toolbarScroll.scrollerStyle = .overlay
    toolbarScroll.autohidesScrollers = true
    toolbarScroll.hasHorizontalScroller = true
    addSubview(toolbarScroll)
    modeTrack.wantsLayer = true
    modeTrack.layer?.cornerRadius = 9
    toolbar.addSubview(modeTrack)
    actionDivider.wantsLayer = true
    toolbar.addSubview(actionDivider)
    func button(_ title: String, _ style: CalendarToolbarButton.Style, _ hint: String, action: @escaping () -> Void) -> NSButton {
      let b = CalendarToolbarButton(NativeLanguage.text(title), action: action)
      b.style = style
      b.font = .systemFont(ofSize: 13, weight: .medium)
      b.toolTip = NativeLanguage.text(hint)
      b.setAccessibilityLabel(NativeLanguage.text(hint))
      toolbar.addSubview(b)
      toolbarButtons.append((b, title, hint))
      return b
    }
    _ = button("←",.icon("arrow.left"),"返回编辑器") { [weak self] in self?.close() }
    _ = button("今天",.today,"今天") { [weak self] in guard let self else { return }; self.go(to: TodoDay(local: self.app.dateTodoClock())) }
    for (direction,label) in [(-1,"‹"),(1,"›")] {
      _ = button(label,.icon(direction < 0 ? "chevron.left" : "chevron.right"),direction < 0 ? "上一个时间段" : "下一个时间段") { [weak self] in self?.advance(direction) }
    }
    titleButton = button(period.title,.period,"选择年份和月份") { [weak self] in self?.showJump() }
    titleButton.font = .systemFont(ofSize: 17, weight: .semibold)
    titleButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
    for mode in CalendarMode.allCases {
      modeButtons.append(button(mode.label,.mode,mode.label) { [weak self] in self?.setMode(mode) })
    }
    undoButton = button("撤销",.icon("arrow.uturn.backward"),"撤销上一次安排") { [weak self] in self?.undoSchedule() }
    updateUndo()
    reminderButton = button("提醒",.reminders,"查看待办提醒") { [weak self] in self?.showReminders() }
    backgroundButton = button("后台：关",.background,"开启后关闭窗口时保留后台运行；完全退出后不再提醒") { [weak self] in
      guard let self else { return }; self.app.setCalendarBackground(self.app.calendarStatusItem == nil)
    }
    _ = button("＋",.create,"新建待办") { [weak self] in guard let self else { return }; self.newTask(start: self.period.date, end: self.period.date) }
    updateLanguage()
    addSubview(grid)
    redraw()
    if let previous = app.lastCalendarViewport { grid.restore(position: previous.top, visible: previous.visible) }
    app.window.makeFirstResponder(self)
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown,.keyUp]) { [weak self] event in
      if let self, event.window === self.window, self.app.formatPopover?.isShown != true, self.jump?.isShown != true,
        self.app.window.attachedSheet == nil, event.modifierFlags.intersection([.command,.control,.option]).isEmpty,
        self.handleToolbarKey(event) { return nil }
      guard event.type == .keyDown else { return event }
      if let self, self.drag.dragging, event.keyCode == 53 { self.drag.cancel(); return nil }
      guard let self, event.window === self.app.window, self.jump?.isShown != true, self.app.formatPopover?.isShown != true,
        self.app.window.attachedSheet == nil, !(self.app.window.firstResponder is NSTextView),
        event.modifierFlags.intersection([.command,.control]).isEmpty, [123,124].contains(event.keyCode) else { return event }
      self.advanceWithKeyboard(event.keyCode == 123 ? -1 : 1)
      return nil
    }
    clockTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.grid.updateClock() }
  }
  private func handleToolbarKey(_ event: NSEvent) -> Bool {
    guard [36,48,49,76].contains(event.keyCode) else { return false }
    let responder = window?.firstResponder
    let buttons = toolbarButtons.map(\.button).filter(\.isEnabled)
    let index = buttons.firstIndex { $0 === responder }
    switch event.keyCode {
    case 48:
      var sequence: [NSView] = buttons + grid.keyboardStops
      let sidebar = app.todoPane.superview != nil ? app.todoViewFocusStops.first : app.firstDetailFocusStop
      if let sidebar { sequence.append(sidebar) }
      let position = sequence.firstIndex { $0 === responder }
      guard responder === self || position != nil else { return false }
      if event.type == .keyDown {
        armedToolbarButton = nil
        let back = event.modifierFlags.contains(.shift)
        let next = position.map { $0 + (back ? -1 : 1) } ?? (back ? -1 : 0)
        if next == -1 {
          window?.makeFirstResponder(app.navigationCollapseButton)
          return true
        }
        guard sequence.indices.contains(next) else { return false }
        let target = sequence[next]
        window?.makeFirstResponder(target)
        if target !== grid.timeArea { target.scrollToVisible(target.bounds) }
      }
      return true
    case 36,76:
      guard let index else { return false }
      if event.type == .keyDown { buttons[index].performClick(nil) }
      return true
    case 49:
      guard let index else { armedToolbarButton = nil; return false }
      let button = buttons[index]
      if event.type == .keyDown {
        if !event.isARepeat { armedToolbarButton = button }
      } else {
        let armed = armedToolbarButton
        armedToolbarButton = nil
        if armed === button { button.performClick(nil) }
      }
      return true
    default: return false
    }
  }
  @objc func close() {
    guard app.calendarWorkspace === self else { return }
    drag.cancel()
    grid.dateSelection.clear()
    clockTimer?.invalidate()
    locateTimer?.invalidate()
    if let monitor { NSEvent.removeMonitor(monitor) }
    jump?.close()
    if app.formatPopover?.isShown == true { app.formatPopover?.close() }
    app.lastCalendarViewport = (period,grid.viewportPosition,grid.visibleMonth)
    app.calendarWorkspace = nil
    removeFromSuperview()
    for key in Self.settings {
      if let value = todoSettings[key] { app.todoPreferences.set(value, forKey: key) }
      else { app.todoPreferences.removeObject(forKey: key) }
    }
    if let previousDetail {
      if app.visibleDetailPanel != previousDetail { app.toggleDetailPanel(previousDetail,persist:false) }
    } else if let shown = app.visibleDetailPanel { app.toggleDetailPanel(shown,persist:false) }
    app.lastDetailPanel = lastDetail
    if leftVisible { app.showWorkspacePane() }
    app.editorTopBar?.isHidden = false
    app.updateNavigationButtons()
    app.documentSplit.layoutPanes()
    app.refreshDocumentTodos()
    if app.todoPane.superview == nil && app.reminderTimer == nil { app.workspaceTodos.stop() }
    if let view = previousResponder as? NSView, view.window === app.window { app.window.makeFirstResponder(view) }
    else { app.window.makeFirstResponder(app.focused) }
  }
  var firstToolbarControl: NSView? { toolbarButtons.first(where: { $0.button.isEnabled })?.button }
  override func layout() {
    super.layout()
    guard let start = toolbarButtons.firstIndex(where: { $0.button === modeButtons.first }) else { return }
    let nav = toolbarButtons.prefix(start).map(\.button)
    let modes = toolbarButtons.dropFirst(start).prefix(modeButtons.count).map(\.button)
    let actions = toolbarButtons.dropFirst(start + modes.count).map(\.button)
    let inset: CGFloat = bounds.width < 620 ? 9 : 14
    let width = max(0, bounds.width - inset * 2)
    let modeWidth = modes.map { $0.width(compact: false) }.max() ?? 38
    let modeSpan = CGFloat(modes.count) * (modeWidth + 2) + 4
    func span(_ group: [CalendarToolbarButton], compact: Bool) -> CGFloat {
      group.reduce(0) { $0 + $1.width(compact: compact) + 4 } - 4
    }
    let left = span(nav, compact: false)
    let right = span(actions, compact: false)
    let gap: CGFloat = 24
    let wrap = left + modeSpan + span(actions, compact: true) + gap + 10 > width
    let compact = (wrap ? 0 : left + 10) + modeSpan + right + gap > width
    let actionSpan = span(actions, compact: compact)
    let required = modeSpan + gap + actionSpan
    let available = max(width, wrap ? max(left, required) : left + 10 + required)
    let height: CGFloat = wrap ? 92 : 60
    toolbarScroll.frame = NSRect(x: inset, y: 0, width: width, height: height)
    toolbar.frame = NSRect(x: 0, y: 0, width: available, height: height)
    let navY: CGFloat = wrap ? 24 : height / 2
    let controlY: CGFloat = wrap ? 64 : navY
    func place(_ group: [CalendarToolbarButton], x: CGFloat, y: CGFloat) {
      var offset = x
      for button in group {
        let w = button.width(compact: compact)
        button.frame = .init(x: offset, y: y - 15, width: w, height: 30)
        offset += w + 4
      }
    }
    place(nav, x: 0, y: navY)
    let actionX = available - actionSpan
    let modeX = wrap ? 0 : actionX - gap - modeSpan
    modeTrack.frame = .init(x: modeX, y: controlY - 17, width: modeSpan, height: 34)
    modeTrack.layer?.backgroundColor = NativeTheme.color("text").withAlphaComponent(0.06).cgColor
    for (i, button) in modes.enumerated() {
      button.frame = .init(x: modeX + 3 + CGFloat(i) * (modeWidth + 2), y: controlY - 14, width: modeWidth, height: 28)
    }
    actionDivider.frame = .init(x: actionX - gap/2, y: controlY - 10, width: 1, height: 20)
    actionDivider.layer?.backgroundColor = NativeTheme.color("text").withAlphaComponent(0.13).cgColor
    place(actions, x: actionX, y: controlY)
    grid.frame = NSRect(x: inset, y: height, width: width, height: max(0, bounds.height - height - inset))
  }
  func showVisibleMonth(_ day: TodoDay) {
    titleButton.title = CalendarPeriod.monthTitle(day)
    needsLayout = true
  }
  func locate(_ item: WorkspaceTodo, schedule: TodoSchedule) {
    guard let day = TodoDay(schedule.start) else { return }
    locateTimer?.invalidate()
    located = (day,item.key)
    go(to: day)
    grid.reveal(day, time: schedule.allDay ? nil : schedule.startTime)
    app.window.makeFirstResponder(self)
    locateTimer = Timer.scheduledTimer(withTimeInterval: 6,repeats: false) { [weak self] _ in
      self?.located = nil
      self?.grid.clearHighlight()
    }
  }
  func updateLanguage() {
    setAccessibilityLabel(NativeLanguage.text("日历"))
    for key in toolbarButtons {
      let button = key.button
      if let i = modeButtons.firstIndex(of: button) {
        let label = CalendarMode.allCases[i].label
        button.title = NativeLanguage.current == "en" ? NativeLanguage.text(label + "视图") : label
        button.toolTip = button.title
      } else {
        button.title = button === titleButton ? period.title : NativeLanguage.text(key.title)
        button.toolTip = NativeLanguage.text(key.hint)
      }
      button.setAccessibilityLabel(button.toolTip)
      button.needsDisplay = true
    }
    updateReminders()
    if grid.superview != nil {
      if period.mode == .month, let day = grid.visibleMonth { titleButton.title = CalendarPeriod.monthTitle(day) }
      grid.reload(resetScroll: false)
    }
  }
  func updateTheme() {
    layer?.backgroundColor = NativeTheme.color("editor-bg-start").cgColor
    toolbarButtons.forEach { $0.button.needsDisplay = true }
    needsLayout = true
    grid.reload(resetScroll: false)
  }
  func updateReminders() {
    let count = app.reminders.pending.count
    let title = NativeLanguage.text("提醒") + (count == 0 ? "" : " " + String(count))
    reminderButton?.title = title
    reminderButton?.setAccessibilityLabel(title)
    reminderButton?.needsDisplay = true
    let enabled = app.calendarStatusItem != nil
    backgroundButton?.title = NativeLanguage.text(enabled ? "后台：开" : "后台：关")
    backgroundButton?.state = enabled ? .on : .off
    backgroundButton?.setAccessibilityValue(backgroundButton?.title)
    if let backgroundButton, let key = toolbarButtons.first(where: { $0.button === backgroundButton }) {
      backgroundButton.toolTip = backgroundButton.title + " · " + NativeLanguage.text(key.hint)
    }
    needsLayout = true
  }
  func showReminders() {
    app.formatPopover?.close()
    app.formatPopover = CalendarReminderPanel(self)
  }
  func updateUndo() {
    undoButton?.isEnabled = app.calendarUndo != nil && !undoing
    undoButton?.alphaValue = undoButton?.isEnabled == true ? 1 : 0.45
  }
  func undoSchedule() {
    guard !undoing, let saved = app.calendarUndo else { return }
    undoing = true
    updateUndo()
    app.performAfterAutomaticSaves { [self] in
      defer { undoing = false; updateUndo(); app.deferredAutomaticSaveSession = app.current }
      do {
        _ = try app.editTodoSchedule(saved.todo, schedule: saved.previous, title: nil, checked: nil)
        app.calendarUndo = nil
      } catch { app.show(error) }
    }
  }
  func refreshEvents(_ snapshot: [WorkspaceTodo]? = nil) {
    let next = (snapshot ?? app.workspaceTodos.all(in: app)).filter { $0.entry.schedule != nil }
    let keys = Set(app.workspaceTodos.documents.keys.filter { app.isWorkspaceDiary($0) && DocumentTodo.isDatedDiary($0) }.map { String($0.lastPathComponent.prefix(10)) })
    guard next != items || keys != diaryDays else { return }
    items = next
    diaryDays = keys
    if grid.superview != nil { grid.reload(resetScroll: false) }
  }
  func advance(_ step: Int) {
    if period.mode == .month, let visible = grid.visibleMonth { period.date = visible }
    period.advance(step)
    redraw()
  }
  func advanceWithKeyboard(_ step: Int) {
    // The original continuous month view advances FullCalendar's active month
    // by one day, then opens the first month of the resulting seven-month range.
    guard period.mode == .month else { advance(step); return }
    guard let pivot = period.date.firstOfMonth()?.adding(days: step),
      let first = pivot.firstOfMonth(offset: -3) else { return }
    period.date = first
    redraw(keyboardRange: CalendarPeriod(date: pivot,mode: .month))
    Timer.scheduledTimer(withTimeInterval: 0.001,repeats: false) { [weak self] _ in
      guard let self, self.app.calendarWorkspace === self, self.keyboardRange?.date == pivot else { return }
      self.grid.reveal(first,time: nil)
      guard let center = self.grid.viewportCenterThursday else { return }
      self.go(to: center)
      self.grid.reveal(first,time: nil)
    }
  }
  func go(to date: TodoDay) { period.date = date; redraw() }
  func setMode(_ mode: CalendarMode) { period.mode = mode; redraw() }
  func remember(_ day: TodoDay) {
    app.todoPreferences.set(["view":period.mode.rawValue,"date":day.key], forKey: Self.preference)
  }
  private func redraw(keyboardRange: CalendarPeriod? = nil) {
    grid.dateSelection.clear()
    self.keyboardRange = keyboardRange
    guard titleButton != nil else { return }
    titleButton.title = period.title
    for (button,mode) in zip(modeButtons,CalendarMode.allCases) {
      button.state = mode == period.mode ? .on : .off
      button.setAccessibilityValue(mode == period.mode ? 1 : 0)
      button.needsDisplay = true
    }
    remember(period.date)
    needsLayout = true
    layoutSubtreeIfNeeded()
    grid.reload(resetScroll: true)
  }
  private func showJump() {
    if jump?.isShown == true { jump?.close(); return }
    let controller = NSViewController(), view = FlippedView()
    view.frame.size = .init(width: 268,height: 82)
    let day = (period.mode == .month ? grid.visibleMonth : nil) ?? period.date
    yearField = NSTextField(string: String(day.year))
    monthField = NSPopUpButton()
    monthField.addItems(withTitles: NativeLanguage.current == "en"
      ? CalendarPeriod.months.map { String($0.prefix(3)) } : (1...12).map { "\($0) 月" })
    monthField.selectItem(at: day.month-1)
    for (i, pair) in [("年",yearField as NSView),("月",monthField as NSView)].enumerated() {
      let label = NSTextField(labelWithString: NativeLanguage.text(pair.0))
      label.frame = .init(x: 12+90*i,y: 10,width: 80,height: 20)
      pair.1.frame = .init(x: 12+90*i,y: 34,width: 84,height: 28)
      view.addSubview(label); view.addSubview(pair.1)
    }
    let submit = NSButton(title: NativeLanguage.text("跳转"), target: self, action: #selector(submitJump))
    submit.frame = .init(x: 193,y: 32,width: 64,height: 31)
    submit.keyEquivalent = "\r"
    view.addSubview(submit)
    controller.view = view
    let popup = NSPopover()
    popup.contentViewController = controller; popup.behavior = .transient; popup.animates = false
    jump = popup
    popup.show(relativeTo: titleButton.bounds, of: titleButton, preferredEdge: .maxY)
    yearField.selectText(nil)
  }
  @objc private func submitJump() {
    guard let year = Int(yearField.stringValue), year >= 1, let day = TodoDay(year: year, month: monthField.indexOfSelectedItem+1, day: 1) else { yearField.selectText(nil); return }
    let popup = jump
    jump = nil
    popup?.close()
    go(to: day)
    app.window.makeFirstResponder(titleButton)
  }
  func newTask(start: TodoDay, end: TodoDay, from: Int? = nil, until: Int? = nil) {
    func clock(_ minute: Int?) -> JSONValue {
      minute.map { .string(String(format: "%02d:%02d", $0 / 60, $0 % 60)) } ?? .null
    }
    app.showNewCalendarTask(.object(["startDate":.string(start.key),"endDate":.string(end.key),
      "allDay":.bool(from == nil),"startTime":clock(from),"endTime":clock(until),"reminderMinutes":.null]))
  }
}

extension CalendarWorkspace {
  func dayMenu(_ day: TodoDay) -> NSMenu? {
    guard let root = app.workspace else { return nil }
    do {
      let diaries = try app.calendarDiaries(for: day.key,in: root)
      let menu = NSMenu()
      func add(_ title: String, _ symbol: String, _ action: @escaping () -> Void) {
        let item = LinkMenuItem(title,action: action)
        item.image = NSImage(systemSymbolName: symbol,accessibilityDescription: nil)
        menu.addItem(item)
      }
      add("新建待办","plus") { [weak self] in self?.newTask(start: day,end: day) }
      if !diaries.isEmpty { add("打开当天日记","doc") { [weak self] in self?.openDiary(day) } }
      add("新建日记","plus") { [weak self] in self?.openDiary(day) }
      if !diaries.isEmpty {
        menu.addItem(.separator())
        add("删除当天日记","trash") { [weak self] in self?.requestDiaryDeletion(day) }
        menu.items.last?.attributedTitle = NSAttributedString(string: NativeLanguage.text("删除当天日记"),attributes: [.foregroundColor:NSColor.systemRed])
      }
      return menu
    } catch { app.show(error); return nil }
  }

  private func requestDiaryDeletion(_ day: TodoDay) {
    guard let root = app.workspace else { return }
    do {
      let diaries = try app.calendarDiaries(for: day.key,in: root)
      guard let first = diaries.first else { throw BundleFailure("这一天还没有日记。") }
      let label = diaries.count == 1 ? first.lastPathComponent : "\(day.key) 的 \(diaries.count) 篇日记"
      let alert = NSAlert()
      alert.messageText = NativeLanguage.current == "en"
        ? "Move " + (diaries.count == 1 ? label : "\(diaries.count) diaries for \(day.key)") + " to the system Trash?"
        : "要删除" + label + "吗？删除后会进入系统废纸篓。"
      alert.addButton(withTitle: NativeLanguage.text("取消")).keyEquivalent = "\u{1b}"
      alert.addButton(withTitle: NativeLanguage.text("删除")).hasDestructiveAction = true
      alert.beginSheetModal(for: app.window) { [weak self] response in
        guard response == .alertSecondButtonReturn, let self, self.app.workspace == root else { return }
        self.app.performAfterAutomaticSaves {
          do {
            for url in diaries where FileManager.default.fileExists(atPath: url.path) {
              guard try self.app.trashWorkspaceEntry(url) != nil else { break }
            }
            self.app.refreshDocumentTodos()
          } catch { self.app.show(error) }
        }
      }
    } catch { app.show(error) }
  }

  func openDiary(_ day: TodoDay) {
    guard let root = app.workspace else { return }
    do {
      let url = try app.calendarDiaryURL(for: day.key, in: root)
      if !FileManager.default.fileExists(atPath: url.path) {
        let fm = FileManager.default, directory = url.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appendingPathComponent(".diary-" + UUID().uuidString + ".kangaroo")
        let store = try BundleStore.create(at: staged)
        defer { try? fm.removeItem(at: staged) }
        let title = day.key + "日记"
        let empty = JSONValue.object(["type":.string("doc"),"content":.array([.object(["type":.string("paragraph")])])])
        try store.save(BundleStore.document(empty, titled: title), markdownStyle: .diaryTemplate)
        try store.updateWorkspaceMetadata(title: title)
        do { try WorkspaceFiles.moveExclusive(staged, to: url); app.recordWorkspaceArrival(url) }
        catch { if WorkspaceFiles.entry(url)?.kind != .bundle { throw error } }
        app.reloadWorkspaceTree()
      }
      close()
      if url.pathExtension.lowercased() == "textbundle" {
        if let existing = app.sessions.first(where: { $0.store.url == url }) { app.activateSession(existing) }
        else {
          let session = Session(try BundleStore(url: url, workspaceRoot: root, legacyCacheDirectory: app.legacyDatabaseCacheDirectory))
          app.sessions.append(session)
          if app.sessions.count == 1 { app.render(); app.restoreTabState() } else { app.activateSession(session) }
        }
      } else { app.open(url) }
    } catch { app.show(error) }
  }
}
