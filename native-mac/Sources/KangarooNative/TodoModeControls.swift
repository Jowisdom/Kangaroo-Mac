import AppKit

private struct TodoButtonTransition {
  var from: CGFloat = 0
  var to: CGFloat = 0
  var start: TimeInterval = 0
  var duration: TimeInterval = 0

  func value(at now: TimeInterval) -> CGFloat {
    guard duration > 0, now < start+duration else { return to }
    let x = CGFloat(max(0,(now-start)/duration))
    // CSS ease is cubic-bezier(0.25, 0.1, 0.25, 1). Solve x(t) before evaluating y(t).
    func component(_ t: CGFloat,_ a: CGFloat,_ b: CGFloat) -> CGFloat {
      let u = 1-t
      return 3*u*u*t*a + 3*u*t*t*b + t*t*t
    }
    var low: CGFloat = 0, high: CGFloat = 1
    for _ in 0..<12 {
      let middle = (low+high)/2
      if component(middle,0.25,0.25) < x { low = middle } else { high = middle }
    }
    return from+(to-from)*component((low+high)/2,0.1,1)
  }

  mutating func set(_ target: CGFloat, at now: TimeInterval) {
    guard to != target else { return }
    from = value(at: now)
    to = target
    start = now
    duration = 0.14*Double(abs(to-from))
  }
}

final class TodoModeButton: PopoverActionButton {
  static func labelInk(selected: Bool) -> NSColor {
    let base = NativeTheme.color("right-sidebar-bg-start")
    let surface = selected
      ? NativeTheme.composite(NativeTheme.color("sidebar-tab-active-end"), over: base) : base
    return NativeTheme.readableInk(
      NativeTheme.color(selected ? "accent-contrast" : "right-text-muted"), on: surface)
  }
  private var tint = TodoButtonTransition(), offset = TodoButtonTransition()
  private var redrawTimer: Timer?
  private var mousePressed = false
  var keyboardPressed = false { didSet { updateAppearance() } }

  private func updateAppearance() {
    let now = ProcessInfo.processInfo.systemUptime
    tint.set(hovered ? 1 : 0, at: now)
    offset.set(keyboardPressed || mousePressed ? 1 : 0, at: now)
    needsDisplay = true
    guard redrawTimer == nil else { return }
    let timer = Timer(timeInterval: 1.0/60, repeats: true) { [weak self] timer in
      guard let self else { timer.invalidate(); return }
      self.needsDisplay = true
      let now = ProcessInfo.processInfo.systemUptime
      if now >= max(self.tint.start+self.tint.duration,self.offset.start+self.offset.duration) {
        timer.invalidate()
        self.redrawTimer = nil
      }
    }
    redrawTimer = timer
    RunLoop.main.add(timer,forMode: .common)
  }
  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    updateAppearance()
  }
  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    updateAppearance()
  }
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    mousePressed = true
    updateAppearance()
    super.mouseDown(with: event)
    mousePressed = false
    updateAppearance()
  }
  override func resignFirstResponder() -> Bool {
    keyboardPressed = false
    return super.resignFirstResponder()
  }
  override func draw(_ dirtyRect: NSRect) {
    let pressed = state == .on
    let now = ProcessInfo.processInfo.systemUptime
    let rect = bounds.offsetBy(dx: 0, dy: offset.value(at: now))
    let shape = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
    let start = NativeTheme.color("sidebar-tab-active-start")
    if pressed {
      NSGradient(starting: start, ending: NativeTheme.color("sidebar-tab-active-end"))?.draw(in: shape, angle: 45)
    } else {
      start.withAlphaComponent(start.alphaComponent * 0.36 * tint.value(at: now)).setFill()
      shape.fill()
    }
    let label = NSAttributedString(string: title, attributes: [
      .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
      .foregroundColor: Self.labelInk(selected: pressed)
    ])
    if window?.firstResponder === self {
      NativeTheme.color("right-text").setStroke()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).stroke()
    }
    let size = label.size()
    label.draw(at: .init(x: rect.midX - size.width/2, y: rect.midY - size.height/2))
  }
}

final class TodoModeControls: NSStackView {
  weak var owner: NativeApp?
  let buttons: [TodoModeButton]
  private var monitor: Any?

  init(_ app: NativeApp) {
    owner = app
    buttons = ["按文档", "按日期"].enumerated().map { index, title in
      TodoModeButton(title) { [weak app] in app?.switchTodoMode(date: index == 1) }
    }
    super.init(frame: .zero)
    orientation = .horizontal
    alignment = .centerY
    distribution = .fillEqually
    spacing = 4
    // v3 reserves an 11-point scrollbar gutter even for short lists.
    edgeInsets = .init(top: 6, left: 6, bottom: 6, right: 17)
    setAccessibilityRole(.group)
    setAccessibilityLabel(NativeLanguage.text("待办查看方式"))
    for button in buttons {
      button.setAccessibilityRole(.button)
      addArrangedSubview(button)
      button.heightAnchor.constraint(equalToConstant: 28).isActive = true
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    guard window != nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown,.keyUp]) { [weak self] event in
      guard let self, self.handleKey(event) else { return event }
      return nil
    }
  }
  deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

  func select(date: Bool) {
    for (index, button) in buttons.enumerated() {
      let selected = (index == 1) == date
      button.state = selected ? .on : .off
      button.setAccessibilityValue(selected ? 1 : 0)
      button.needsDisplay = true
    }
  }

  private func handleKey(_ event: NSEvent) -> Bool {
    guard let owner, let window, event.window === window, window.attachedSheet == nil,
      owner.formatPopover?.isShown != true, !isHiddenOrHasHiddenAncestor,
      event.modifierFlags.intersection([.command,.option,.control]).isEmpty,
      let focused = window.firstResponder as? NSButton else { return false }
    if event.keyCode == 48 {
      var sequence = owner.todoViewFocusStops
      if owner.calendarWorkspace == nil, let upstream = owner.enabledFormatButtons.last ?? owner.formatPaneButton {
        sequence.insert(upstream,at: 0)
      }
      guard let index = sequence.firstIndex(of: focused) else { return false }
      let next = index + (event.modifierFlags.contains(.shift) ? -1 : 1)
      guard sequence.indices.contains(next), (buttons.contains(where: { $0 === focused || $0 === sequence[next] }) ||
        (owner.calendarWorkspace == nil && index == 0 && next == 1)) else { return false }
      if event.type == .keyDown { window.makeFirstResponder(sequence[next]) }
      return true
    }
    guard let button = focused as? TodoModeButton, buttons.contains(button) else { return false }
    switch event.keyCode {
    case 36,76:
      if event.type == .keyDown { button.performClick(nil) }
    case 49:
      if event.type == .keyDown { button.keyboardPressed = true }
      else if button.keyboardPressed { button.keyboardPressed = false; button.performClick(nil) }
    case 123,124: return owner.calendarWorkspace == nil
    case 125,126: break
    default: return false
    }
    return true
  }
}

extension NativeApp {
  var todoViewFocusStops: [NSButton] {
    let header = [todoSortButton,todoHideButton].compactMap { $0 }.filter { !$0.isHidden }
    let following: NSButton? = showingDateTodos ? dateTodoButtons.first :
      (todoRows.arrangedSubviews.compactMap { $0 as? DocumentTodoRow }.first?.arrangedSubviews.first as? NSButton) ?? firstDetailFocusStop
    return header + todoModeControl.buttons + [following].compactMap { $0 }
  }
}
