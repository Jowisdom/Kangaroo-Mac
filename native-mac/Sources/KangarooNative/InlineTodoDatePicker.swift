import AppKit
import KangarooCore

final class InlineTodoDatePicker: NSObject, FormatPanelPresentation {
  private weak var owner: NativeApp?
  private weak var session: Session?
  private let source: URL, taskID: String, trigger: Int?, anchor: NSRect
  private let controller = NSViewController()
  private let canClear: Bool
  private var month: TodoDay, selected: TodoDay
  private var controls: [NSButton] = []
  private weak var spaceButton: NSButton?
  private var monitor: Any?
  var isShown: Bool { controller.isViewLoaded && controller.view.superview != nil }
  var contentViewController: NSViewController? { controller }
  var contentSize: NSSize {
    get { controller.view.frame.size }
    set { controller.view.setFrameSize(newValue) }
  }

  init(owner: NativeApp, session: Session, task: JSONValue, trigger: Int?, anchor: NSRect) {
    self.owner = owner
    self.session = session
    self.source = session.store.url
    self.trigger = trigger
    self.anchor = anchor
    taskID = task["attrs"]["id"].string.trimmingCharacters(in: .whitespacesAndNewlines)
    let previous = task["attrs"]["calendar"]
    selected = TodoDay(previous["startDate"].string) ?? TodoDay(local: owner.dateTodoClock())
    month = selected.firstOfMonth()!
    canClear = previous != .null && !(owner.isWorkspaceDiary(source) && DocumentTodo.isDatedDiary(source))
    super.init()
    let card = FlippedView()
    card.wantsLayer = true
    card.layer?.backgroundColor = NativeTheme.color("editor-bg-start").cgColor
    card.layer?.borderColor = NativeTheme.color("button-border").cgColor
    card.layer?.borderWidth = 1
    card.layer?.cornerRadius = 10
    card.layer?.shadowColor = NSColor.black.cgColor
    card.layer?.shadowOpacity = 0.26
    card.layer?.shadowRadius = 12
    card.layer?.shadowOffset = .init(width: 0, height: -5)
    card.setAccessibilityRole(.group)
    card.setAccessibilitySubrole(.dialog)
    card.setAccessibilityLabel(NativeLanguage.text("选择待办日期"))
    controller.view = card
  }

  func show() {
    guard let owner, let host = owner.window.contentView else { return }
    host.addSubview(controller.view, positioned: .above, relativeTo: nil)
    drawMonth()
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown,.keyUp,.leftMouseDown,.rightMouseDown]) { [weak self] event in
      self?.handle(event) == true ? nil : event
    }
    NotificationCenter.default.addObserver(self, selector: #selector(position), name: NSWindow.didResizeNotification, object: owner.window)
  }
  @objc private func position() {
    guard let host = controller.view.superview else { return }
    let rect = host.convert(anchor, from: nil), size = contentSize
    let top = host.isFlipped ? rect.minY : host.bounds.height - rect.maxY
    let bottom = top + rect.height + 5
    let y = max(8, bottom + size.height <= host.bounds.height - 8 ? bottom : min(top-size.height-5, host.bounds.height-size.height-8))
    controller.view.setFrameOrigin(.init(x: max(8, min(rect.minX, host.bounds.width-size.width-8)),
      y: host.isFlipped ? y : host.bounds.height-y-size.height))
  }
  private func drawMonth() {
    guard let owner else { return }
    let card = controller.view
    card.subviews.forEach { $0.removeFromSuperview() }
    controls = []
    let width = min(NativeLanguage.current == "en" ? 310 : 270, (card.superview?.bounds.width ?? 326) - 16)
    let inset: CGFloat = 13, gap: CGFloat = 2
    let cell = (width - 2 * inset - 6 * gap) / 7
    let columns = month.weekday
    let weeks = (columns + month.daysInMonth + 6) / 7
    contentSize = .init(width: width, height: 127 + CGFloat(weeks) * 32)
    func label(_ text: String, _ frame: NSRect, weight: NSFont.Weight = .regular, size: CGFloat = 13) {
      let v = NSTextField(labelWithString: text)
      v.font = .systemFont(ofSize: size, weight: weight)
      v.textColor = NativeTheme.color(weight == .regular ? "text-muted" : "text")
      v.alignment = .center
      v.frame = frame
      card.addSubview(v)
    }
    func button(_ title: String, _ frame: NSRect, action: @escaping () -> Void) -> InlineDateButton {
      let b = InlineDateButton(title, action: action)
      b.frame = frame
      b.ink = "text"
      b.font = .systemFont(ofSize: 14)
      b.setAccessibilityLabel(title)
      card.addSubview(b)
      controls.append(b)
      return b
    }
    for offset in [-1,1] {
      let nav = button(offset == -1 ? "‹" : "›", .init(x: offset == -1 ? inset : width-inset-29, y: 13, width: 29, height: 25)) { [weak self] in
        guard let self, let next = self.month.firstOfMonth(offset: offset) else { return }
        self.month = next
        self.drawMonth()
      }
      nav.font = .systemFont(ofSize: 21)
    }
    label(CalendarPeriod.monthTitle(month), .init(x: 45, y: 16, width: width-90, height: 22), weight: .semibold, size: 14)
    var x = inset
    let today = TodoDay(local: owner.dateTodoClock())
    for (title, day) in [("今天", today as TodoDay?), ("明天", today.adding(days: 1)), ("清除日期", nil)] where title != "清除日期" || canClear {
      let title = NativeLanguage.text(title)
      let w = ceil((title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width) + 16
      _ = button(title, .init(x: x, y: 46, width: w, height: 30)) { [weak self] in self?.choose(day) }
      x += w + 8
    }
    for (i, weekday) in ["日","一","二","三","四","五","六"].enumerated() {
      label(NativeLanguage.current == "en" ? CalendarPeriod.weekdays[i] : weekday, .init(x: inset + CGFloat(i)*(cell+gap), y: 91, width: cell, height: 20))
    }
    var focus: NSButton?
    for d in 1...month.daysInMonth {
      let date = TodoDay(year: month.year, month: month.month, day: d)!
      let i = columns + d - 1
      let b = button(String(d), .init(x: inset+CGFloat(i%7)*(cell+gap), y: 116+CGFloat(i/7)*32, width: cell, height: 30)) { [weak self] in self?.choose(date) }
      b.setAccessibilityLabel(date.key)
      if date == selected {
        b.state = .on
        b.setAccessibilityValue(1)
        focus = b
      } else if focus == nil && d == 1 { focus = b }
    }
    position()
    owner.window.makeFirstResponder(focus)
  }

  func handle(_ event: NSEvent) -> Bool {
    guard let owner, let session, owner.current === session, session.store.url == source, event.window === owner.window else { close(); return false }
    if event.type == .keyUp {
      guard event.keyCode == 49, let button = spaceButton else { return false }
      spaceButton = nil
      if owner.window.firstResponder === button { button.performClick(nil) }
      return true
    }
    if event.type != .keyDown {
      if !controller.view.bounds.contains(controller.view.convert(event.locationInWindow, from: nil)) { close() }
      return false
    }
    guard let responder = owner.window.firstResponder as? NSView else { return false }
    if !responder.isDescendant(of: controller.view) {
      // The dialog is inserted between the last sidebar control and the
      // document tabs in the v3 keyboard order.
      guard event.keyCode == 48 else { return false }
      let backwards = event.modifierFlags.contains(.shift)
      if backwards && responder === owner.currentTabButton { return owner.window.makeFirstResponder(controls.last) }
      if !backwards && responder === owner.detailToggleButton { return owner.window.makeFirstResponder(controls.first) }
      return false
    }
    if event.keyCode == 53 { close(); owner.window.makeFirstResponder(owner.focused); return true }
    if let step = [123:-1,124:1,125:7,126:-7][Int(event.keyCode)], let next = selected.adding(days: step) {
      selected = next
      month = next.firstOfMonth()!
      drawMonth()
      return true
    }
    if event.keyCode == 48, let index = controls.firstIndex(where: { $0 === owner.window.firstResponder }) {
      let backwards = event.modifierFlags.contains(.shift)
      let next = index + (backwards ? -1 : 1)
      if controls.indices.contains(next) { owner.window.makeFirstResponder(controls[next]) }
      else if backwards, let sidebar = owner.detailToggleButton { owner.window.makeFirstResponder(sidebar) }
      else if backwards { owner.window.selectPreviousKeyView(nil) }
      else if let tab = owner.currentTabButton { owner.window.makeFirstResponder(tab) }
      else { owner.window.selectNextKeyView(nil) }
      return true
    }
    if event.keyCode == 49, let button = owner.window.firstResponder as? NSButton, controls.contains(button) {
      if !event.isARepeat { spaceButton = button }
      return true
    }
    if [36,76].contains(event.keyCode), let button = owner.window.firstResponder as? NSButton, controls.contains(button) {
      button.performClick(nil)
      return true
    }
    return false
  }
  func choose(_ day: TodoDay?) {
    guard isShown, let owner, let session else { return }
    close()
    owner.performAfterAutomaticSaves {
      defer { owner.deferredAutomaticSaveSession = owner.current }
      do { try owner.applyInlineTodoDate(day, taskID: self.taskID, trigger: self.trigger, session: session, source: self.source) }
      catch { owner.show(error) }
    }
  }
  func close() {
    if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    NotificationCenter.default.removeObserver(self)
    controller.view.removeFromSuperview()
    if owner?.formatPopover === self { owner?.formatPopover = nil }
  }
}
