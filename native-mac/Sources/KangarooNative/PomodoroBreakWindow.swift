import AppKit

private func breakColor(_ rgb: Int, alpha: CGFloat = 1) -> NSColor {
  NSColor(
    srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
    blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

private final class BreakButton: PopoverActionButton {
  var primary = false
  override func draw(_ rect: NSRect) {
    let dy: CGFloat = isHighlighted ? 3 : hovered ? -2 : 0
    let box = bounds.insetBy(dx: 0.5, dy: 0.5).offsetBy(dx: 0, dy: dy)
    let path = NSBezierPath(roundedRect: box, xRadius: 14, yRadius: 14)
    NSGradient(
      starting: primary ? breakColor(0xf98775) : .white,
      ending: primary ? breakColor(0xe56657) : breakColor(0xf7ece3))?.draw(in: path, angle: 90)
    breakColor(primary ? 0xd76051 : 0xe6d6ca).setStroke()
    path.stroke()
    let text = NSAttributedString(
      string: title,
      attributes: [
        .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
        .foregroundColor: primary ? breakColor(0x31150e) : breakColor(0x70534a),
      ])
    text.draw(at: .init(x: box.midX - text.size().width / 2, y: box.midY - text.size().height / 2))
  }
}
private final class BreakScreen: NSView {
  let model: PomodoroTimer
  var dismiss: (() -> Void)?
  private var buttons: [BreakButton] = []
  private weak var armedButton: BreakButton?
  private var card = CGRect.zero, tomato = CGRect.zero
  private let eyebrow = NSTextField(labelWithString: "A LITTLE MOMENT FOR YOU")
  private let heading = NSTextField(wrappingLabelWithString: "")
  private let detail = NSTextField(wrappingLabelWithString: "")
  private let count = NSTextField(labelWithString: "")
  private let hint = NSTextField(labelWithString: NativeLanguage.text("按 Esc 收起 · 计时会继续"))
  override var isFlipped: Bool { true }
  init(_ model: PomodoroTimer) {
    self.model = model
    super.init(frame: .zero)
    for label in [eyebrow, heading, detail, count, hint] {
      label.alignment = .center
      addSubview(label)
    }
  }
  required init?(coder: NSCoder) { fatalError() }
  func refresh() {
    armedButton = nil
    buttons.forEach { $0.removeFromSuperview() }
    buttons = []
    hint.stringValue = NativeLanguage.text("按 Esc 收起 · 计时会继续")
    let choices =
      model.phase == .workComplete
      ? [
        ("开始休息 · \(model.breakMinutes) 分钟", "break"), ("推迟 5 分钟", "snooze"), ("继续工作", "work"),
        ("停止", "stop"),
      ] : [("继续工作", "work"), ("停止", "stop"), ("收起", "dismiss")]
    for (name, action) in choices {
      let label = action == "break" && NativeLanguage.current == "en"
        ? "Break · \(model.breakMinutes) min" : NativeLanguage.text(name)
      let button = BreakButton(label) { [weak self] in
        guard let self else { return }
        if action != "break" { self.dismiss?() }
        switch action {
        case "break": self.model.startBreak()
        case "snooze": self.model.snooze()
        case "work": self.model.startWork()
        case "stop": self.model.stop()
        default: break
        }
      }
      button.primary = buttons.isEmpty
      buttons.append(button)
      addSubview(button)
    }
    switch model.phase {
    case .rest:
      heading.stringValue = NativeLanguage.text("好好休息片刻")
      detail.stringValue = NativeLanguage.text("看看远方，活动一下身体，给自己一点放松的时间。")
    case .breakComplete:
      heading.stringValue = NativeLanguage.text("休息结束啦")
      detail.stringValue = NativeLanguage.text("准备好后，再开启一段专注时光吧。")
    default:
      heading.stringValue = NativeLanguage.text("专注完成，休息一下吧")
      detail.stringValue = NativeLanguage.text("辛苦啦，给自己一点时间恢复能量。")
    }
    count.isHidden = model.phase != .rest
    updateCountdown()
    window?.makeFirstResponder(self)
    needsLayout = true
    needsDisplay = true
  }
  func updateCountdown() {
    guard !count.isHidden else { return }
    let seconds = Int(ceil(Double(model.remaining) / 1000))
    let text = String(format: "%02d:%02d", seconds / 60, seconds % 60)
    if count.stringValue != text {
      count.stringValue = text
      needsLayout = true
    }
  }
  override var acceptsFirstResponder: Bool { true }
  func handleKey(_ event: NSEvent) -> Bool {
    let current = buttons.firstIndex { $0 === window?.firstResponder }
    if event.type == .keyUp {
      guard event.keyCode == 49, let armedButton else { return false }
      self.armedButton = nil
      armedButton.highlight(false)
      if window?.firstResponder === armedButton { armedButton.performClick(nil) }
      return true
    }
    if event.keyCode == 48 && !buttons.isEmpty {
      armedButton?.highlight(false)
      armedButton = nil
      let backward = event.modifierFlags.contains(.shift)
      let next =
        ((current ?? (backward ? 0 : -1)) + (backward ? -1 : 1) + buttons.count) % buttons.count
      window?.makeFirstResponder(buttons[next])
      needsDisplay = true
      return true
    }
    if let current, event.keyCode == 49 {
      armedButton = buttons[current]
      armedButton?.highlight(true)
      return true
    }
    if let current, [36, 76].contains(event.keyCode) {
      buttons[current].performClick(nil)
      return true
    }
    return false
  }
  override func layout() {
    super.layout()
    let compact = bounds.height <= 650
    let width = min(660, bounds.width * 0.94)
    let inner = max(1, width - (compact ? 62 : 82))
    let titleSize = min(34, max(25, bounds.width * 0.03))
    let clockSize = min(68, max(40, bounds.width * 0.06))
    func place(
      _ label: NSTextField, _ top: CGFloat, _ height: CGFloat, _ size: CGFloat, _ color: Int,
      _ weight: NSFont.Weight, _ kerning: CGFloat = 0
    ) {
      let style = NSMutableParagraphStyle()
      style.alignment = .center
      style.lineBreakMode = .byWordWrapping
      let font =
        label === count
        ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        : NSFont.systemFont(ofSize: size, weight: weight)
      label.attributedStringValue = NSAttributedString(
        string: label.stringValue,
        attributes: [
          .font: font, .foregroundColor: breakColor(color), .kern: kerning, .paragraphStyle: style,
        ])
      // NSTextField draws from the top of its cell; center the ink in the CSS line box.
      let fontHeight = ceil(font.ascender - font.descender + font.leading)
      label.frame = CGRect(
        x: bounds.midX - inner / 2, y: card.minY + top + max(0, (height - fontHeight) / 2),
        width: inner, height: height)
    }
    let titleTop: CGFloat = compact ? 158 : 228
    let titleHeight = ceil(titleSize * 1.40 * 2) / 2
    let detailTop = titleTop + titleHeight + 12
    let detailWidth = min(420, inner)
    let measure = (detail.stringValue as NSString).boundingRect(
      with: NSSize(width: max(1, detailWidth - 4), height: 200), options: [.usesLineFragmentOrigin],
      attributes: [.font: NSFont.systemFont(ofSize: 15)])
    let detailHeight: CGFloat = max(1, ceil(measure.height / 22)) * 27
    let countTop = detailTop + detailHeight + (compact ? 14 : 24) - 3
    let countHeight = round(clockSize * 1.175)
    let actionsTop = count.isHidden ? countTop + 3 : countTop + countHeight + 18
    let widths = buttons.map {
      min(
        inner,
        (($0.title as NSString).size(withAttributes: [
          .font: NSFont.systemFont(ofSize: 14, weight: .semibold)
        ]).width) + 40)
    }
    var rows: [[Int]] = [[]]
    var rowWidth: CGFloat = 0
    for (i, w) in widths.enumerated() {
      if rowWidth > 0 && rowWidth + 11 + w > inner {
        rows.append([])
        rowWidth = 0
      }
      rows[rows.count - 1].append(i)
      rowWidth += (rowWidth == 0 ? 0 : 11) + w
    }
    let hintTop = actionsTop + CGFloat(rows.count) * 59 - 11 + (compact ? 16 : 27)
    let height = hintTop + 16.5 + (compact ? 23 : 35)
    card = CGRect(
      x: bounds.midX - width / 2, y: max(0, bounds.midY - height / 2), width: width, height: height)
    for (n, row) in rows.enumerated() {
      let w = row.reduce(CGFloat(0)) { $0 + widths[$1] } + CGFloat(max(0, row.count - 1)) * 11
      var x = bounds.midX - w / 2
      for i in row {
        buttons[i].frame = CGRect(
          x: x, y: card.minY + actionsTop + CGFloat(n) * 59, width: widths[i], height: 48)
        x += widths[i] + 11
      }
    }
    let scale: CGFloat = compact ? 0.7 : 1
    tomato = CGRect(
      x: bounds.midX - 63 * scale, y: card.minY + (compact ? 61.95 : 87), width: 126 * scale,
      height: 113 * scale)
    place(eyebrow, compact ? 23 : 41, 14, 12, 0xc67b66, .heavy, 2.4)
    place(heading, titleTop, titleHeight, titleSize, 0x573a35, .bold, titleSize * 0.02)
    place(detail, detailTop, detailHeight, 15, 0x987970, .regular)
    detail.frame.origin.x = bounds.midX - detailWidth / 2
    detail.frame.size.width = detailWidth
    if !count.isHidden {
      place(count, countTop, countHeight, clockSize, 0xbf5a4f, .bold, clockSize * 0.04)
    }
    place(hint, hintTop, 16.5, 12, 0xb39b90, .regular)
    needsDisplay = true
  }
  override func draw(_ rect: NSRect) {
    breakColor(0xf9ece2).setFill()
    bounds.fill()
    for (x, y, r, c) in [(0.82, 0.75, 0.48, 0xf7d7c8), (0.20, 0.12, 0.40, 0xfffdf5)] {
      let point = CGPoint(x: bounds.width * x, y: bounds.height * y)
      NSGradient(starting: breakColor(c), ending: breakColor(c, alpha: 0))?.draw(
        fromCenter: point, radius: 0, toCenter: point, radius: max(bounds.width, bounds.height) * r,
        options: [])
    }
    let shape = NSBezierPath(roundedRect: card, xRadius: 38, yRadius: 38)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = breakColor(0xa76d51, alpha: 0.19)
    shadow.shadowBlurRadius = 55
    shadow.shadowOffset = NSSize(width: 0, height: 30)
    shadow.set()
    breakColor(0xfff9f2).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(
      starting: breakColor(0xfffdf9, alpha: 0.93), ending: breakColor(0xfff5ec, alpha: 0.875))?
      .draw(in: shape, angle: 60)
    NSColor.white.setStroke()
    shape.stroke()
    NSGraphicsContext.saveGraphicsState()
    let unit = tomato.width / 126
    let transform = NSAffineTransform()
    transform.translateX(by: tomato.minX, yBy: tomato.minY)
    transform.scale(by: unit)
    transform.concat()
    let box = CGRect(x: 0, y: 0, width: 126, height: 113)
    let fruit = NSBezierPath(roundedRect: box, xRadius: 59, yRadius: 54)
    shadow.shadowColor = breakColor(0xba6a4f, alpha: 0.28)
    shadow.shadowBlurRadius = 18
    shadow.shadowOffset = .init(width: 0, height: 16)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    breakColor(0xe75d52).setFill()
    fruit.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(
      colorsAndLocations: (breakColor(0xfb786a), 0), (breakColor(0xe75d52), 0.65),
      (breakColor(0xca433d), 1))?.draw(in: fruit, angle: 55)
    NSGraphicsContext.saveGraphicsState()
    fruit.addClip()
    let highlight = CGPoint(x: 38, y: 25)
    NSGradient(starting: breakColor(0xffaaa0), ending: breakColor(0xffaaa0, alpha: 0))?.draw(
      fromCenter: highlight, radius: 0, toCenter: highlight, radius: 53, options: [])
    NSGraphicsContext.restoreGraphicsState()
    func glyph(
      _ text: String, _ center: CGPoint, _ size: CGFloat, _ rgb: Int, _ spacing: CGFloat = 0
    ) {
      let s = NSAttributedString(
        string: text,
        attributes: [
          .font: NSFont.systemFont(ofSize: size), .foregroundColor: breakColor(rgb), .kern: spacing,
        ])
      s.draw(at: CGPoint(x: center.x - s.size().width / 2, y: center.y - s.size().height / 2))
    }
    glyph("• ᴗ •", CGPoint(x: 63, y: 64), 22, 0x8b3933, 3)
    let turn = NSAffineTransform()
    turn.translateX(by: 63, yBy: -2)
    turn.rotate(byDegrees: 20)
    turn.concat()
    glyph("✿", CGPoint(x: 0, y: 3), 63, 0x57764b)
    glyph("✿", .zero, 63, 0x729961)
    NSGraphicsContext.restoreGraphicsState()
    for button in buttons {
      NSGraphicsContext.saveGraphicsState()
      shadow.shadowColor = breakColor(
        button.primary ? 0xda7963 : 0xb77c60, alpha: button.primary ? 0.24 : 0.14)
      shadow.shadowBlurRadius = button.primary ? 12 : 9
      shadow.shadowOffset = .init(width: 0, height: 5)
      shadow.set()
      breakColor(button.primary ? 0xc9574b : 0xe6d6ca).setFill()
      let box = button.frame.insetBy(dx: 0.5, dy: 0.5).offsetBy(dx: 0, dy: 4)
      NSBezierPath(roundedRect: box, xRadius: 14, yRadius: 14).fill()
      NSGraphicsContext.restoreGraphicsState()
    }
    if let focused = buttons.first(where: { $0 === window?.firstResponder }) {
      let ring = NSBezierPath(
        roundedRect: focused.frame.insetBy(dx: -4.5, dy: -4.5), xRadius: 18, yRadius: 18)
      ring.lineWidth = 3
      breakColor(0x5889b7).setStroke()
      ring.stroke()
    }
  }
}

final class PomodoroBreakWindow: NSWindow {
  private let screenView: BreakScreen
  override var canBecomeKey: Bool { true }
  init(_ model: PomodoroTimer, screen: NSScreen) {
    screenView = BreakScreen(model)
    super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    level = .screenSaver
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    contentView = screenView
    screenView.dismiss = { [weak self] in self?.orderOut(nil) }
  }
  func present() {
    screenView.refresh()
    makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  func updateCountdown() { if isVisible { screenView.updateCountdown() } }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown && event.keyCode == 53 {
      orderOut(nil)
      return
    }
    if (event.type == .keyDown || event.type == .keyUp) && screenView.handleKey(event) { return }
    super.sendEvent(event)
  }
}

extension NativeApp {
  func startPomodoroTicker() {
    guard pomodoroTicker == nil else { return }
    pomodoro.onChange = { [weak self] in
      if let self, self.visibleDetailPanel == .pomodoro { self.pomodoroPane.refresh() }
    }
    pomodoro.onOverlay = { [weak self] phase in
      guard let self else { return }
      if let override = self.pomodoroOverlayOverride {
        override(phase)
        return
      }
      guard
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
          ?? NSScreen.main
      else { return }
      if self.pomodoroBreakWindow == nil {
        self.pomodoroBreakWindow = PomodoroBreakWindow(self.pomodoro, screen: screen)
      }
      self.pomodoroBreakWindow?.setFrame(screen.frame, display: false)
      self.pomodoroBreakWindow?.present()
    }
    pomodoro.onChime = { [weak self] in
      if let override = self?.pomodoroChimeOverride { override() } else { PomodoroChime.play() }
    }
    let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      guard let self else { return }
      self.pomodoro.tick()
      if self.pomodoro.phase.running && self.visibleDetailPanel == .pomodoro {
        self.pomodoroPane.updateDisplay(runtime: true)
      }
      self.pomodoroBreakWindow?.updateCountdown()
    }
    pomodoroTicker = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  func stopPomodoroTicker() {
    pomodoroTicker?.invalidate()
    pomodoroTicker = nil
    pomodoroBreakWindow?.orderOut(nil)
    pomodoroBreakWindow = nil
  }
}

private enum PomodoroChime {
  // The four overlapping triangle tones and their second harmonics follow the v3 alert envelope.
  private static let sound: NSSound? = {
    let rate = 44100
    let duration = 1.76
    var pcm = Data()
    func word<T: FixedWidthInteger>(_ n: T, into data: inout Data) {
      var bytes = n.littleEndian
      withUnsafeBytes(of: &bytes) { data.append(contentsOf: $0) }
    }
    let notes = [523.25, 659.25, 783.99, 1046.5]
    let omega = 2 * Double.pi * 2600 / Double(rate)
    let c = cos(omega)
    let a = sin(omega) / (2 * pow(10, 0.35 / 20))
    var x1 = 0.0
    var x2 = 0.0
    var y1 = 0.0
    var y2 = 0.0
    for i in 0..<Int(Double(rate) * duration) {
      let t = Double(i) / Double(rate) - 0.02
      var x = 0.0
      for (j, f) in notes.enumerated() {
        let dt = t - 0.34 * Double(j)
        guard dt >= 0, dt < 0.70 else { continue }
        let amp =
          dt < 0.04 ? 0.0001 * pow(1800, dt / 0.04) : 0.18 * pow(1 / 1800, (dt - 0.04) / 0.64)
        let phase = 2 * Double.pi * f * dt
        x += amp * (asin(sin(phase)) * 2 / Double.pi + (dt < 0.68 * 0.82 ? sin(2 * phase) : 0))
      }
      let y = ((1 - c) / 2 * (x + 2 * x1 + x2) + 2 * c * y1 - (1 - a) * y2) / (1 + a)
      x2 = x1
      x1 = x
      y2 = y1
      y1 = y
      word(Int16(max(-32767, min(32767, y * 32767))), into: &pcm)
    }
    var wav = Data("RIFF".utf8)
    word(UInt32(36 + pcm.count), into: &wav)
    wav.append(Data("WAVEfmt ".utf8))
    word(UInt32(16), into: &wav)
    word(UInt16(1), into: &wav)
    word(UInt16(1), into: &wav)
    word(UInt32(rate), into: &wav)
    word(UInt32(rate * 2), into: &wav)
    word(UInt16(2), into: &wav)
    word(UInt16(16), into: &wav)
    wav.append(Data("data".utf8))
    word(UInt32(pcm.count), into: &wav)
    wav.append(pcm)
    return NSSound(data: wav)
  }()
  static func play() {
    sound?.stop()
    sound?.play()
  }
}
