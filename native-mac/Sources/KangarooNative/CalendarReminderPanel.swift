import AppKit
import CoreText

private final class ReminderShade: NSView {
  var resized: (() -> Void)?
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
  override func layout() { super.layout(); resized?() }
}

// Chromium uses the system font for Latin and PingFang for Chinese, with
// each wrapped line taking the metrics of the fonts present on that line.
private struct ReminderText {
  let lines: [(NSAttributedString,CGFloat)]
  init(_ value: String,width: CGFloat,color: NSColor) {
    let text = NSAttributedString(string: value,attributes: [.font:NSFont.systemFont(ofSize: 14),.foregroundColor:color])
    let typesetter = CTTypesetterCreateWithAttributedString(text)
    var start = 0, result: [(NSAttributedString,CGFloat)] = []
    while start < text.length {
      let count = max(1,CTTypesetterSuggestLineBreak(typesetter,start,max(1,width)))
      let line = text.attributedSubstring(from: NSRange(location: start,length: count))
      let hasWide = line.string.unicodeScalars.contains { $0.value >= 0x2e80 }
      result.append((line,hasWide ? 20 : 16.5))
      start += count
    }
    lines = result
  }
  var height: CGFloat { lines.reduce(0) { $0+$1.1 } }
  func draw(in rect: NSRect,centered: Bool) {
    var top = rect.midY-height/2
    for (line,h) in lines {
      let width = line.size().width
      line.draw(at: .init(x: centered ? rect.midX-width/2 : rect.minX,y: top+(h-line.size().height)/2))
      top += h
    }
  }
}

private final class ReminderLabel: NSTextField {
  override func draw(_ dirtyRect: NSRect) {
    ReminderText(stringValue,width: bounds.width,color: NativeTheme.color("text")).draw(in: bounds,centered: false)
  }
}

private final class ReminderButton: PopoverActionButton {
  override func draw(_ dirtyRect: NSRect) {
    if window?.firstResponder === self {
      NSGradient(starting: NativeTheme.color("sidebar-tab-active-start"),ending: NativeTheme.color("sidebar-tab-active-end"))?.draw(in: bounds,angle: 45)
    } else if hovered {
      let color = NativeTheme.color("sidebar-tab-active-start")
      color.withAlphaComponent(color.alphaComponent*0.36).setFill()
      bounds.fill()
    }
    let active = window?.firstResponder === self
    let text = ReminderText(title,width: bounds.width-24,color: active ? NativeTheme.calendarSelectionInk : NativeTheme.color("text"))
    text.draw(in: bounds,centered: true)
  }
}

final class CalendarReminderPanel: NSObject, FormatPanelPresentation {
  private let calendar: CalendarWorkspace
  private let controller = NSViewController(), shade = ReminderShade(), card = FlippedView(), document = FlippedView()
  private let scroll = NSScrollView(), footer = FlippedView(), heading = NSTextField(labelWithString: NativeLanguage.text("待办提醒"))
  private var labels: [NSTextField] = [], controls: [ReminderButton] = [], lines: [NSView] = []
  private lazy var closeButton = ReminderButton(NativeLanguage.text("关闭")) { [weak self] in self?.close() }
  private var monitor: Any?
  private weak var spaceButton: ReminderButton?
  var contentViewController: NSViewController? { controller }
  var contentSize: NSSize { get { card.frame.size } set {} }
  var isShown: Bool { shade.superview != nil }

  init(_ calendar: CalendarWorkspace) {
    self.calendar = calendar
    super.init()
    guard let host = calendar.window?.contentView else { return }
    controller.view = shade
    shade.frame = host.bounds; shade.autoresizingMask = [.width,.height]
    shade.wantsLayer = true; shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.42).cgColor
    card.wantsLayer = true; card.layer?.cornerRadius = 12; card.layer?.borderWidth = 1
    card.layer?.borderColor = NativeTheme.color("button-border").cgColor
    card.layer?.backgroundColor = NativeTheme.color("editor-bg-start").cgColor
    card.setAccessibilityRole(.group); card.setAccessibilitySubrole(.dialog); card.setAccessibilityLabel(NativeLanguage.text("待办提醒"))
    scroll.automaticallyAdjustsContentInsets = false
    scroll.contentInsets = NSEdgeInsets()
    scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay; scroll.drawsBackground = false
    scroll.documentView = document; card.addSubview(scroll)
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self,selector: #selector(positionFooter),name: NSView.boundsDidChangeNotification,object: scroll.contentView)
    footer.wantsLayer = true; footer.layer?.backgroundColor = NativeTheme.color("editor-bg-start").cgColor
    footer.addSubview(closeButton); footer.addChromeSeparator(.top); card.addSubview(footer)
    heading.font = .systemFont(ofSize: 16.1,weight: .bold); document.addSubview(heading)
    shade.addSubview(card); host.addSubview(shade,positioned: .above,relativeTo: nil)
    shade.resized = { [weak self] in self?.layoutPanel() }
    reload()
    shade.window?.makeFirstResponder(controls.first ?? closeButton)
    scroll.contentView.scroll(to: .zero)
    scroll.reflectScrolledClipView(scroll.contentView)
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown,.keyUp]) { [weak self] event in
      guard let self, event.window === self.shade.window else { return event }
      let buttons = self.controls + [self.closeButton]
      let current = self.shade.window?.firstResponder as? ReminderButton
      switch event.keyCode {
      case 53: if event.type == .keyDown { self.close() }; return nil
      case 48:
        if event.type == .keyDown {
          let back = event.modifierFlags.contains(.shift), index = buttons.firstIndex { $0 === current }
          self.focus(buttons[((index ?? (back ? 0 : -1)) + (back ? -1 : 1) + buttons.count) % buttons.count])
        }
        return nil
      case 49:
        if event.type == .keyDown {
          if !event.isARepeat { self.spaceButton = current }
        } else {
          let armed = self.spaceButton; self.spaceButton = nil
          if let current, current === armed { current.performClick(nil) }
        }
        return nil
      case 115,116,119,121,125,126:
        if event.type == .keyDown { self.scrollPage(event.keyCode) }
        return nil
      case 36,76:
        if let current, event.type == .keyDown { current.performClick(nil) }
        return nil
      default: return event
      }
    }
  }
  private func scrollPage(_ key: UInt16) {
    let clip = scroll.contentView
    let end = max(0,document.frame.height-clip.bounds.height)
    let step = max(1,clip.bounds.height-20)
    let y: CGFloat
    switch key {
    case 115: y = 0
    case 119: y = end
    case 125: y = clip.bounds.minY+40
    case 126: y = clip.bounds.minY-40
    case 116: y = clip.bounds.minY-step
    default: y = clip.bounds.minY+step
    }
    clip.scroll(to: NSPoint(x: 0,y: min(end,max(0,y))))
    scroll.reflectScrolledClipView(clip)
  }
  private func focus(_ button: ReminderButton) {
    shade.window?.makeFirstResponder(button)
    if button !== closeButton {
      let r = button.frame
      let clip = scroll.contentView
      let top = clip.bounds.minY, visible = max(1,clip.bounds.height-65)
      let y = r.minY < top ? r.minY-4 : r.maxY > top+visible ? r.maxY-visible+4 : top
      clip.scroll(to: clip.constrainBoundsRect(.init(x: 0,y: max(0,y),width: clip.bounds.width,height: clip.bounds.height)).origin)
      scroll.reflectScrolledClipView(clip)
    }
  }
  private func reload() {
    for v in labels as [NSView] + controls + lines { v.removeFromSuperview() }
    labels = []; controls = []; lines = []
    let items = calendar.app.reminders.pending
    for item in items {
      let title = item.todo.entry.text.isEmpty ? NativeLanguage.text("待办") : item.todo.entry.text
      let display = title.split { [" ", "\t", "\n", "\r", "\r\n", "\u{c}"].contains($0) }.joined(separator: " ")
      let label = ReminderLabel(wrappingLabelWithString: display)
      labels.append(label); document.addSubview(label)
      let open = ReminderButton(NativeLanguage.text("打开")) { [weak self] in
        guard let self else { return }
        let app = self.calendar.app
        self.close(); self.calendar.close(); app.openWorkspaceTodo(item.todo)
      }
      let snooze = ReminderButton(NativeLanguage.text("10 分钟后")) { [weak self] in
        guard let self else { return }
        let app = self.calendar.app
        app.reminders.snooze(item.key,now: app.dateTodoClock()); self.changed()
      }
      let dismiss = ReminderButton(NativeLanguage.text("知道了")) { [weak self] in
        guard let self else { return }
        self.calendar.app.reminders.dismiss(item.key); self.changed()
      }
      for b in [open,snooze,dismiss] { controls.append(b); document.addSubview(b) }
      let line = NSView(); line.wantsLayer = true; line.layer?.backgroundColor = NativeTheme.color("button-border").cgColor
      document.addSubview(line); lines.append(line)
    }
    if items.isEmpty {
      let empty = NSTextField(labelWithString: NativeLanguage.text("暂无待处理提醒。"))
      labels.append(empty); document.addSubview(empty)
    }
    labels.forEach { $0.font = .systemFont(ofSize: 14.4); $0.textColor = NativeTheme.color("text") }
    layoutPanel()
  }
  private func changed() {
    calendar.updateReminders(); shade.window?.makeFirstResponder(shade); reload()
  }
  private func layoutPanel() {
    let w = min(482,max(64,shade.bounds.width-30)), maxH = max(64,shade.bounds.height-38)
    func place(_ inset: CGFloat) -> CGFloat {
      let width = max(1,w-42-inset)
      heading.frame = .init(x: 20,y: 20,width: width,height: 22.5)
      var y: CGFloat = 54.5
      for (i,label) in labels.enumerated() {
        if controls.isEmpty { label.frame = .init(x: 20,y: y,width: width,height: 20); y+=20; break }
        let natural = (label.stringValue as NSString).size(withAttributes: [.font:NSFont.systemFont(ofSize: 14)]).width
        let flexible = max(0,width-18)
        let scale = min(1,max(0,flexible-72)/max(1,natural+130.805))
        let ws = [max(38,24+28*scale),max(41.914,24+60.805*scale),max(38,24+42*scale)]
        let lw = max(1,flexible-ws.reduce(0,+))
        let lh = ReminderText(label.stringValue,width: lw,color: .labelColor).height
        let bh = ws.enumerated().map { index,w in
          14+ReminderText(controls[i*3+index].title,width: w-24,color: .labelColor).height
        }
        let height = max(lh,bh.max()!)
        label.frame = .init(x: 20,y: y+7+(height-lh)/2,width: lw,height: lh)
        var x = 20+lw+6
        for j in 0..<3 {
          controls[i*3+j].frame = .init(x: x,y: y+7+(height-bh[j])/2,width: ws[j],height: bh[j]); x += ws[j]+6
        }
        y += height+15
        lines[i].frame = .init(x: 20,y: y-1,width: width,height: 1)
      }
      return y+12+65
    }
    var height = place(0)
    let inset: CGFloat = height+2 > maxH ? 11 : 0
    if inset > 0 { height = place(inset) }
    let h = min(height+2,maxH)
    card.frame = .init(x: (shade.bounds.width-w)/2,y: (shade.bounds.height-h)/2,width: w,height: h)
    scroll.frame = card.bounds.insetBy(dx: 1,dy: 1)
    document.frame = .init(x: 0,y: 0,width: w-2,height: height)
    footer.frame = .init(x: 21,y: h-66,width: max(1,w-42-inset),height: 65)
    positionFooter()
    closeButton.frame = .init(x: footer.bounds.width-52,y: 11,width: 52,height: 34)
  }
  @objc private func positionFooter() {
    let natural = document.frame.height-64-scroll.contentView.bounds.minY
    footer.setFrameOrigin(.init(x: 21,y: min(card.bounds.height-46,natural)))
  }
  func close() {
    guard isShown else { return }
    NotificationCenter.default.removeObserver(self)
    if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    shade.removeFromSuperview()
    calendar.window?.makeFirstResponder(calendar.reminderButton)
    if calendar.app.formatPopover === self { calendar.app.formatPopover = nil }
  }
}
