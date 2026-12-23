import AppKit

private func brown(_ value: Int) -> NSColor {
  NSColor(
    srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
    blue: CGFloat(value & 255) / 255, alpha: 1)
}

private final class TomatoButton: PopoverActionButton {
  enum Appearance { case mode, circle, play }
  var buttonStyle = Appearance.mode
  var symbol = ""
  func modeLines(width: CGFloat) -> [String] {
    if NativeLanguage.current == "en" {
      let font = NSFont.systemFont(ofSize: 12, weight: .bold)
      if (title as NSString).size(withAttributes: [.font: font]).width <= width - 6 { return [title] }
      return title.split(separator: " ").map(String.init)
    }
    let perLine = max(1, Int((width - 6) / 12))
    let characters = Array(title)
    return stride(from: 0, to: characters.count, by: perLine).map {
      String(characters[$0..<min(characters.count, $0 + perLine)])
    }
  }
  override func draw(_ dirty: NSRect) {
    let active = state == .on
    let rect = bounds.offsetBy(
      dx: 0, dy: isHighlighted ? 2 : hovered && buttonStyle == .mode ? -1 : 0)
    let glyph: CGFloat
    let color: NSColor
    switch buttonStyle {
    case .mode:
      let path = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
      if active {
        let style = PomodoroPane.selectedModeColors()
        style.background.setFill()
        path.fill()
        color = style.ink
      } else {
        if hovered || window?.firstResponder === self {
          NativeTheme.color("panel-hover").setFill()
          path.fill()
        }
        color = NativeTheme.color("text-soft")
      }
      glyph = 13
      let label = NSAttributedString(
        string: title,
        attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: color])
      let lines = modeLines(width: bounds.width)
      let groupTop = rect.midY - (17 + CGFloat(lines.count) * 16.5) / 2
      for (i, line) in lines.enumerated() {
        let text = NSAttributedString(
          string: line, attributes: label.attributes(at: 0, effectiveRange: nil))
        text.draw(
          at: .init(x: rect.midX - text.size().width / 2, y: groupTop + 17 + CGFloat(i) * 16.5))
      }
    case .circle, .play:
      let main = buttonStyle == .play
      let face = rect.insetBy(dx: 1, dy: 1)
      let shape = NSBezierPath(ovalIn: face)
      NSGradient(
        starting: main ? brown(0xf0ac73) : brown(0xfffaf4),
        ending: main ? brown(0xc15929) : brown(0xeddbc9))?.draw(in: shape, angle: 90)
      glyph = main ? 32 : 18
      color = main ? .white : brown(0x79503b)
    }
    if window?.firstResponder === self {
      NativeTheme.color("right-text").setStroke()
      let ring = bounds.insetBy(dx: 2, dy: 2)
      let outline = buttonStyle == .mode ? NSBezierPath(roundedRect: ring, xRadius: 10, yRadius: 10)
        : NSBezierPath(ovalIn: ring)
      outline.lineWidth = 2
      outline.stroke()
    }
    if let icon = PomodoroArtwork.image(symbol, size: glyph, color: color) {
      let w = icon.size.width
      let h = icon.size.height
      let lines = CGFloat(modeLines(width: bounds.width).count)
      let y = buttonStyle == .mode ? rect.midY - (17 + lines * 16.5) / 2 + 6.5 : rect.midY
      icon.draw(
        in: NSRect(x: rect.midX - w / 2, y: y - h / 2, width: w, height: h), from: .zero,
        operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
  }
}

private final class TomatoContent: NSView {
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    for case let button as TomatoButton in subviews {
      let main = button.buttonStyle == .play
      NSGraphicsContext.saveGraphicsState()
      let shadow = NSShadow()
      shadow.shadowColor = brown(main ? 0xa9542a : 0x8b5637).withAlphaComponent(main ? 0.27 : 0.20)
      shadow.shadowBlurRadius = main ? 10 : 8
      shadow.shadowOffset = .init(width: 0, height: 4)
      shadow.set()
      brown(main ? 0x9b421f : 0xd3b69f).setFill()
      NSBezierPath(ovalIn: button.frame.insetBy(dx: 1, dy: 1).offsetBy(dx: 0, dy: 4)).fill()
      NSGraphicsContext.restoreGraphicsState()
    }
  }
}

private final class TomatoRange: NSSlider {
  var update: ((Int, Bool) -> Void)?
  private var startValue: Double?
  convenience init(_ limits: ClosedRange<Int>, label: String) {
    self.init(frame: .zero)
    minValue = Double(limits.lowerBound)
    maxValue = Double(limits.upperBound)
    isContinuous = true
    target = self
    action = #selector(changed)
    controlSize = .small
    setAccessibilityLabel(label)
  }
  override func draw(_ dirtyRect: NSRect) {
    if window?.firstResponder === self {
      NativeTheme.color("right-text").setStroke()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9).stroke()
    }
    let accent = NativeTheme.color("accent")
    let border = NativeTheme.color("button-border")
    let track = NSRect(x: 0.5, y: bounds.midY - 3.5, width: max(1, bounds.width - 1), height: 7)
    let shape = NSBezierPath(roundedRect: track, xRadius: 3.5, yRadius: 3.5)
    border.withAlphaComponent(border.alphaComponent * 0.65).setFill()
    shape.fill()
    let fraction = CGFloat((doubleValue - minValue) / (maxValue - minValue))
    let knobX = 9.5 + fraction * max(0, bounds.width - 19)
    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    accent.setFill()
    NSRect(x: 0, y: track.minY, width: knobX, height: 7).fill()
    NSGraphicsContext.restoreGraphicsState()
    border.withAlphaComponent(border.alphaComponent * 0.72).setStroke()
    shape.stroke()
    let knob = NSBezierPath(
      ovalIn: NSRect(x: knobX - 7.5, y: bounds.midY - 7.5, width: 15, height: 15))
    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowColor = NativeTheme.color("accent-strong").withAlphaComponent(0.20)
    glow.shadowBlurRadius = 6
    glow.shadowOffset = .init(width: 0, height: 3)
    glow.set()
    accent.setFill()
    knob.fill()
    NSGraphicsContext.restoreGraphicsState()
    knob.lineWidth = 2
    NativeTheme.color("panel").setStroke()
    knob.stroke()
  }
  @objc private func changed() {
    needsDisplay = true
    update?(Int(doubleValue.rounded()), startValue == nil)
  }
  override func mouseDown(with event: NSEvent) {
    startValue = doubleValue
    window?.makeFirstResponder(self)
    let fraction = (doubleValue - minValue) / (maxValue - minValue)
    let center = 9.5 + fraction * max(0, bounds.width - 19)
    let x = convert(event.locationInWindow, from: nil).x
    if abs(x - center) > 8.5 { track(event) }
  }
  private func track(_ event: NSEvent) {
    let x = convert(event.locationInWindow, from: nil).x
    // v3 maps the pointer over the track content, excluding both 1pt borders and the 17pt thumb.
    let fraction = min(1, max(0, (x - 8.5) / max(1, bounds.width - 19)))
    let step = (minValue + fraction * (maxValue - minValue)).rounded()
    if step != doubleValue {
      doubleValue = step
      changed()
    }
  }
  override func mouseDragged(with event: NSEvent) {
    if startValue != nil { track(event) }
  }
  override func mouseUp(with event: NSEvent) {
    guard let original = startValue else { return }
    startValue = nil
    if original != doubleValue { changed() }
  }
  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 123, 125: doubleValue -= 1
    case 124, 126: doubleValue += 1
    case 115: doubleValue = minValue
    case 119: doubleValue = maxValue
    default:
      super.keyDown(with: event)
      return
    }
    changed()
  }
}

private final class TomatoDuration: NSView {
  let title: NSTextField, value = NSTextField(labelWithString: ""), slider: TomatoRange
  private let badge = FlippedView()
  let hint: NSTextField
  override var isFlipped: Bool { true }
  init(_ model: PomodoroTimer, work: Bool) {
    let label = work ? "工作时间" : "休息时间"
    let limits = work ? 1...60 : 5...20
    title = NSTextField(labelWithString: label)
    slider = TomatoRange(limits, label: label)
    hint = NSTextField(
      wrappingLabelWithString: "每格 1 分钟 · 范围 \(limits.lowerBound)-\(limits.upperBound)")
    super.init(frame: .zero)
    title.font = .systemFont(ofSize: 11, weight: .bold)
    value.font = .systemFont(ofSize: 12, weight: .bold)
    value.alignment = .center
    badge.addSubview(value)
    badge.wantsLayer = true
    badge.layer?.cornerRadius = 12
    badge.layer?.borderWidth = 1
    hint.font = .systemFont(ofSize: 10)
    hint.textColor = NativeTheme.color("text-muted")
    for view in [title, badge, slider, hint] as [NSView] { addSubview(view) }
    slider.update = { [weak self, weak model] minutes, commit in
      guard let model else { return }
      self?.set(minutes)
      model.durations(
        work: work ? minutes : model.workMinutes, rest: work ? model.breakMinutes : minutes,
        commit: commit)
    }
  }
  required init?(coder: NSCoder) { fatalError() }
  func set(_ n: Int) {
    title.stringValue = NativeLanguage.text(slider.minValue == 1 ? "工作时间" : "休息时间")
    slider.setAccessibilityLabel(title.stringValue)
    value.stringValue = NativeLanguage.current == "en" ? "\(n) min" : "\(n) 分钟"
    slider.doubleValue = Double(n)
    title.textColor = NativeTheme.color("text-soft")
    value.textColor = NativeTheme.readableInk(NativeTheme.color("accent"), on: NativeTheme.color("right-sidebar-bg-start"))
    badge.layer?.borderColor = NativeTheme.color("button-border").cgColor
  }
  override func layout() {
    super.layout()
    let badgeWidth = min(76, max(56, bounds.width - 78))
    title.frame = NSRect(x: 0, y: 4, width: max(1, bounds.width - badgeWidth - 6), height: 18)
    badge.frame = NSRect(x: bounds.width - badgeWidth, y: 0, width: badgeWidth, height: 24)
    let height = ceil(value.intrinsicContentSize.height)
    value.frame = NSRect(x: 0, y: floor((badge.bounds.height - height) / 2), width: badgeWidth, height: height)
    slider.frame = NSRect(x: 0, y: 28, width: bounds.width, height: 20)
    hint.isHidden = true  // The final v3 stylesheet hides the range hints.
  }
}

final class PomodoroPane: NSView {
  static func selectedModeColors() -> (background: NSColor, ink: NSColor) {
    // Make the painted swatch opaque so its contrast is independent of the
    // translucent tab strip, parent material, and the label's position.
    let base = NativeTheme.color("right-sidebar-bg-start")
    let tint = NativeTheme.color("accent").withAlphaComponent(NativeTheme.current.isDark ? 0.17 : 0.10)
    let background = NativeTheme.composite(tint, over: base)
    let ink = NativeTheme.readableInk(NativeTheme.color("accent-strong"), on: background, minimum: 5.5)
    return (background, ink)
  }

  private unowned let app: NativeApp
  private var model: PomodoroTimer { app.pomodoro }
  private let header = NSView(), title: NSTextField
  private let scroll = NSScrollView(), content = TomatoContent(), tabs = FlippedView(),
    settings = FlippedView()
  private let pill = FlippedView(), fruit = NSTextField(labelWithString: "🍅"),
    cycleLabel = NSTextField(labelWithString: ""),
    caption = NSTextField(wrappingLabelWithString: "")
  private let clock: PomodoroClock
  private var modes: [TomatoButton] = [], actions: [TomatoButton] = []
  private let durations: [TomatoDuration]
  private let statistics: PomodoroStatistics
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  private var keyMonitor: Any?
  private weak var armedButton: NSButton?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let keyMonitor {
      NSEvent.removeMonitor(keyMonitor)
      self.keyMonitor = nil
    }
    guard window != nil else { return }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) {
      [weak self] event in
      self?.handleKey(event) == true ? nil : event
    }
  }
  deinit { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }

  private func handleKey(_ event: NSEvent) -> Bool {
    guard let window, event.window === window, window.attachedSheet == nil,
      app.formatPopover?.isShown != true, !isHiddenOrHasHiddenAncestor,
      event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
      let first = window.firstResponder as? NSView
    else { return false }
    if event.keyCode == 48 {
      let upstream = app.enabledFormatButtons.last ?? app.formatPaneButton
      guard first.isDescendant(of: self) || first === upstream || first === app.rightRail?.buttons.first
      else { return false }
      var sequence: [NSView] = [upstream].compactMap { $0 }
      sequence += modes
      sequence.append(clock.readout)
      if model.canAdjust { sequence.append(clock.dial) }
      sequence += actions
      if model.customOpen { sequence += durations.map(\.slider) }
      sequence += statistics.subviews.compactMap { $0 as? NSButton }
      if let rail = app.rightRail?.buttons.first { sequence.append(rail) }
      guard let index = sequence.firstIndex(of: first) else { return false }
      let next = index + (event.modifierFlags.contains(.shift) ? -1 : 1)
      guard sequence.indices.contains(next) else { return false }
      if event.type == .keyDown {
        armedButton?.highlight(false)
        armedButton = nil
        let target = sequence[next]
        if window.makeFirstResponder(target) { target.scrollToVisible(target.bounds) }
      }
      return true
    }
    guard let button = first as? NSButton, button.isDescendant(of: content),
      !(button is NSPopUpButton)
    else { return false }
    switch event.keyCode {
    case 36, 76:
      if event.type == .keyDown { button.performClick(nil) }
    case 49:
      if event.type == .keyDown {
        armedButton = button
        button.highlight(true)
      } else if armedButton === button {
        armedButton = nil
        button.highlight(false)
        button.performClick(nil)
      }
    default: return false
    }
    return true
  }

  init(_ app: NativeApp) {
    self.app = app
    title = app.sidebarHeading("番茄钟")
    let model = app.pomodoro
    clock = PomodoroClock(model)
    statistics = PomodoroStatistics(model)
    durations = [TomatoDuration(model, work: true), TomatoDuration(model, work: false)]
    super.init(frame: .zero)
    header.addSubview(title)
    header.addChromeSeparator(.bottom)
    addSubview(header)
    addSubview(scroll)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .legacy
    scroll.autohidesScrollers = false
    scroll.verticalScroller?.controlSize = .small
    scroll.automaticallyAdjustsContentInsets = false
    scroll.documentView = content
    for view in [tabs, clock, pill, caption, settings, statistics] as [NSView] {
      content.addSubview(view)
    }
    for mode in PomodoroMode.allCases {
      let button = TomatoButton(mode.title) { [weak model] in model?.choose(mode) }
      button.symbol = ["apple-whole", "mug-saucer", "tree", "gear"][mode.rawValue]
      modes.append(button)
      tabs.addSubview(button)
    }
    for (index, name) in ["重置", "开始", "跳过"].enumerated() {
      let b = TomatoButton(name) { [weak model] in
        switch index {
        case 0: model?.reset()
        case 1: model?.mainAction()
        default: model?.skip()
        }
      }
      b.symbol = ["rotate-left", "play", "forward-step"][index]
      b.buttonStyle = index == 1 ? .play : .circle
      b.setAccessibilityLabel(name)
      actions.append(b)
      content.addSubview(b)
    }
    for view in durations {
      settings.addSubview(view)
    }
    pill.wantsLayer = true
    pill.layer?.backgroundColor = brown(0xefdace).cgColor
    pill.layer?.cornerRadius = 14
    for label in [fruit, cycleLabel] {
      label.font = .systemFont(ofSize: 11, weight: .bold)
      label.textColor = brown(0x886256)
      pill.addSubview(label)
    }
    cycleLabel.alignment = .center
    caption.font = .systemFont(ofSize: 11)
    caption.alignment = .center
    settings.wantsLayer = true
    settings.layer?.borderWidth = 1
    settings.layer?.cornerRadius = 12
    tabs.wantsLayer = true
    tabs.layer?.cornerRadius = 16
    statistics.onHeightChange = { [weak self] in self?.needsLayout = true }
    theme()
    refresh()
  }
  required init?(coder: NSCoder) { fatalError() }
  func theme() {
    wantsLayer = true
    layer?.backgroundColor = NativeTheme.color("right-sidebar-bg-start").cgColor
    title.textColor = NativeTheme.color("right-text")
    caption.textColor = NativeTheme.color("text-muted")
    tabs.layer?.backgroundColor =
      NativeTheme.color("panel-soft").blended(
        withFraction: 0.2, of: NativeTheme.color("button-border"))?.cgColor
    settings.layer?.borderColor = NativeTheme.color("button-border").cgColor
    durations[0].set(model.workMinutes)
    durations[1].set(model.breakMinutes)
    modes.forEach { $0.needsDisplay = true }
    needsLayout = true
  }
  func refresh() {
    // A mode change or committed slider step also calls refresh. Keep keyboard
    // focus on the control that triggered it unless it is about to disappear.
    if let responder = window?.firstResponder as? NSView {
      if !model.customOpen && responder.isDescendant(of: settings) {
        window?.makeFirstResponder(modes[PomodoroMode.custom.rawValue])
      } else if responder === clock.dial && !model.canAdjust {
        window?.makeFirstResponder(clock.readout)
      }
    }
    title.stringValue = NativeLanguage.text("番茄钟")
    for mode in PomodoroMode.allCases {
      let b = modes[mode.rawValue]
      b.title = NativeLanguage.text(mode.title)
      b.setAccessibilityLabel(b.title)
      b.state = model.activeMode == mode ? .on : .off
      b.setAccessibilityValue(b.state == .on ? 1 : 0)
      b.needsDisplay = true
    }
    actions[1].symbol = model.phase == .work ? "pause" : "play"
    for (button, name) in zip(actions, ["重置", model.phase == .work ? "暂停" : "开始", "跳过"]) {
      button.title = NativeLanguage.text(name)
      button.setAccessibilityLabel(button.title)
    }
    actions[1].needsDisplay = true
    settings.isHidden = !model.customOpen
    durations[0].set(model.workMinutes)
    durations[1].set(model.breakMinutes)
    updateDisplay(runtime: false)
    statistics.refresh()
    needsLayout = true
  }
  func updateDisplay(runtime: Bool) {
    clock.refresh()
    let previous = cycleLabel.stringValue
    cycleLabel.stringValue = NativeLanguage.text("今日第 {count} 个番茄钟")
      .replacingOccurrences(of: "{count}", with: String(model.cycle))
    if previous != cycleLabel.stringValue { needsLayout = true }
    let remaining = NativeLanguage.text("剩余") + " " + model.readout
    switch model.phase {
    case .idle:
      caption.stringValue =
        [.longBreak, .shortBreak].contains(model.selectedMode)
        ? NativeLanguage.text("按播放键开始") + " " + NativeLanguage.text(model.selectedMode.title)
        : NativeLanguage.text("按播放键开始专注")
    case .paused: caption.stringValue = NativeLanguage.text("已暂停") + (runtime ? " · " + remaining : "")
    case .workComplete: caption.stringValue = NativeLanguage.text("这一轮专注已经结束。现在休息，或者再推迟几分钟。")
    case .breakComplete: caption.stringValue = NativeLanguage.text("休息时间到了。可以回到当前任务，开始下一轮专注。")
    default:
      let formatter = DateFormatter()
      formatter.dateFormat = "HH:mm"
      let end = Date(timeIntervalSince1970: Double(model.state["endsAt"].int) / 1000)
      caption.stringValue =
        (runtime ? remaining + " · " : "") + NativeLanguage.text("结束于") + " " + formatter.string(from: end)
    }
  }
  override func layout() {
    super.layout()
    header.frame = .init(x: 0, y: 0, width: bounds.width, height: 30)
    title.frame = .init(x: 10, y: 5, width: max(20, bounds.width - 20), height: 20)
    scroll.frame = .init(x: 0, y: 30, width: bounds.width, height: max(0, bounds.height - 30))
    // Keep the clock and controls reachable when the splitter is dragged to its limit.
    let minimum: CGFloat = 224
    let needsHorizontal = scroll.contentSize.width < minimum
    if scroll.hasHorizontalScroller != needsHorizontal { scroll.hasHorizontalScroller = needsHorizontal }
    let w = max(minimum, scroll.contentSize.width)
    let tabWidth = w - 24
    let columns = tabWidth < (NativeLanguage.current == "en" ? 260 : 206) ? 2 : 4
    let cell = (tabWidth - 6) / CGFloat(columns) - 4
    let modeLines = CGFloat(modes.map { $0.modeLines(width: cell).count }.max() ?? 1)
    let extra = (modeLines - 1) * 16.5
    let rowHeight = 53.5 + extra
    tabs.frame = .init(x: 12, y: 12, width: tabWidth, height: 6 + rowHeight * CGFloat(4 / columns))
    for (i, b) in modes.enumerated() {
      b.frame = .init(x: 5 + CGFloat(i % columns) * (cell + 4), y: 5 + CGFloat(i / columns) * rowHeight,
        width: cell, height: rowHeight - 4)
    }
    let stage = max(1, tabWidth - 16)
    let cw = min(320, stage)
    let ch = cw * 424 / 552
    let center = w / 2
    var y = tabs.frame.maxY + 36
    clock.frame = .init(x: center - cw / 2, y: y, width: cw, height: ch)
    y += ch + 12
    let pillWidth = min(stage, ceil(cycleLabel.intrinsicContentSize.width) + 44)
    pill.frame = .init(x: center - pillWidth / 2, y: y, width: pillWidth, height: 28)
    fruit.frame = .init(x: 9, y: 6, width: 18, height: 16)
    cycleLabel.frame = .init(x: 31, y: 5, width: pillWidth - 40, height: 18)
    y += 41
    let controls = min(245, stage)
    let x = center - controls / 2
    for (i, b) in actions.enumerated() {
      let side: CGFloat = i == 1 ? 72 : min(52, (controls - 88) / 2)
      let bx = i == 0 ? x : i == 1 ? center - 36 : x + controls - side
      b.frame = .init(x: bx, y: y + (72 - side) / 2, width: side, height: side)
    }
    y += 85
    caption.frame = .init(x: 20, y: y, width: stage, height: 18)
    let measured = (caption.stringValue as NSString).boundingRect(
      with: NSSize(width: stage, height: 1000), options: [.usesLineFragmentOrigin],
      attributes: [.font: caption.font!]
    ).height
    let height = max(18, ceil(measured))
    caption.frame.size.height = height
    y += height
    if model.customOpen {
      y += 13
      let stacked = stage < 340
      let col = stacked ? stage - 26 : (stage - 38) / 2
      let h: CGFloat = stacked ? 134 : 74
      settings.frame = .init(x: 20, y: y, width: stage, height: h)
      for (i, view) in durations.enumerated() {
        view.frame = .init(x: stacked ? 13 : 13 + CGFloat(i) * (col + 12),
          y: stacked ? 13 + CGFloat(i) * 60 : 13, width: col, height: 48)
      }
      y += h
    }
    y += 32
    let sw = max(1, tabWidth - 4)
    let sh = statistics.layoutForWidth(sw)
    statistics.frame = .init(x: 14, y: y, width: sw, height: sh)
    content.needsDisplay = true
    content.frame = .init(x: 0, y: 0, width: w, height: max(scroll.bounds.height, y + sh + 22))
  }
}
