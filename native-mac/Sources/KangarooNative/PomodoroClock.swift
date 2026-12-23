import AppKit

private enum TomatoArt {
  static func image(_ name: String) -> NSImage? {
    if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "pomodoro") {
      return NSImage(contentsOf: url)
    }
    #if KANGAROO_DISTRIBUTION
    return nil
    #else
    let dev = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("assets/pomodoro")
    return NSImage(contentsOf: dev.appendingPathComponent(name + ".png"))
    #endif
  }
  static let shell = image("tomato-transparent"), mask = image("tomato-mask")
  // Heights sampled along the seam of the original 552 × 424 artwork.
  static let seam: [CGFloat] = [
    259.52, 260.82, 262.96, 265.07, 267.05, 268.92, 270.66, 272.29, 273.81, 275.23, 276.56, 277.79,
    278.93, 279.99, 280.98, 281.9, 282.75, 283.54, 284.28, 284.97, 285.61, 286.21, 286.78, 287.32,
    287.84, 288.33, 288.8, 289.25, 289.67, 290.06, 290.44, 290.79, 291.12, 291.43, 291.71, 291.98,
    292.22, 292.44, 292.64, 292.82, 292.98, 293.12, 293.24, 293.34, 293.42, 293.48, 293.52, 293.55,
    293.55, 293.53, 293.5, 293.45, 293.37, 293.28, 293.17, 293.04, 292.89, 292.73, 292.54, 292.34,
    292.11, 291.87, 291.61, 291.33, 291.03, 290.71, 290.37, 290.02, 289.64, 289.25, 288.84, 288.41,
    287.95, 287.49, 287.0, 286.49, 285.96, 285.42, 284.84, 284.23, 283.55, 282.81, 281.98, 281.06,
    280.06, 278.99, 277.87, 276.73, 275.59, 274.42, 273.19, 271.84, 270.32, 268.55, 266.49, 264.06,
    261.22, 257.91, 254.07, 250.09,
  ]
  static func height(_ x: CGFloat) -> CGFloat {
    let p = max(0, min(CGFloat(seam.count - 1), (x - 76) / 4))
    let i = min(Int(p), seam.count - 2)
    return seam[i] + (p - CGFloat(i)) * (seam[i + 1] - seam[i])
  }
}

private func tomatoColor(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
  NSColor(
    srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
    blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

private func dialFocus(_ view: NSView, curved: Bool) {
  guard view.window?.firstResponder === view else { return }
  let rect = view.bounds.insetBy(dx: 2, dy: 2)
  let ring = NSBezierPath(
    roundedRect: rect, xRadius: curved ? rect.width * 0.28 : 0,
    yRadius: curved ? rect.height * 0.35 : 0)
  tomatoColor(0xa75122).setStroke()
  ring.lineWidth = 2
  ring.stroke()
}

final class PomodoroReadout: ThemedButton {
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override func draw(_ rect: NSRect) {
    defer { if showsKeyboardFocus { dialFocus(self, curved: false) } }
    let size = bounds.width / 0.44 * 0.107
    let label = NSAttributedString(
      string: title,
      attributes: [
        .font: NSFont(name: "Georgia-Bold", size: size)
          ?? .systemFont(ofSize: size, weight: .semibold),
        .kern: -0.058 * size, .foregroundColor: tomatoColor(0x65371d),
      ])
    label.draw(
      at: .init(x: bounds.midX - label.size().width / 2, y: bounds.midY - label.size().height / 2))
  }
}

final class PomodoroDial: NSView {
  weak var clock: PomodoroClock?
  private var origin: (x: CGFloat, minutes: Int)?
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { clock?.model.canAdjust == true }
  override func becomeFirstResponder() -> Bool {
    needsDisplay = true
    return super.becomeFirstResponder()
  }
  override func resignFirstResponder() -> Bool {
    needsDisplay = true
    return super.resignFirstResponder()
  }
  override func draw(_ rect: NSRect) { dialFocus(self, curved: true) }
  override func resetCursorRects() {
    if acceptsFirstResponder { addCursorRect(bounds, cursor: .resizeLeftRight) }
  }
  override func mouseDown(with event: NSEvent) {
    guard let clock, acceptsFirstResponder else { return }
    origin = (event.locationInWindow.x, clock.model.workMinutes)
  }
  override func mouseDragged(with event: NSEvent) {
    guard let clock, let origin else { return }
    let distance = (event.locationInWindow.x - origin.x) * 552 / max(1, clock.bounds.width)
    clock.adjust(CGFloat(origin.minutes) - distance / 7.9, commit: false)
  }
  override func mouseUp(with event: NSEvent) { finishDrag() }
  func finishDrag() {
    guard origin != nil else { return }
    origin = nil
    clock?.model.persist()
  }
  override func scrollWheel(with event: NSEvent) {
    guard let clock, acceptsFirstResponder else {
      super.scrollWheel(with: event)
      return
    }
    step(
      event.scrollingDeltaY > 0 ? 1 : -1, shift: event.modifierFlags.contains(.shift), clock: clock)
  }
  override func keyDown(with event: NSEvent) {
    guard let clock, acceptsFirstResponder, [123, 124, 125, 126].contains(event.keyCode) else {
      super.keyDown(with: event)
      return
    }
    step(
      [124, 126].contains(event.keyCode) ? 1 : -1, shift: event.modifierFlags.contains(.shift),
      clock: clock)
  }
  private func step(_ direction: Int, shift: Bool, clock: PomodoroClock) {
    clock.adjust(CGFloat(clock.model.workMinutes + direction * (shift ? 5 : 1)), commit: true)
  }
  override func accessibilityPerformIncrement() -> Bool {
    guard let clock, acceptsFirstResponder else { return false }
    step(1, shift: false, clock: clock)
    return true
  }
  override func accessibilityPerformDecrement() -> Bool {
    guard let clock, acceptsFirstResponder else { return false }
    step(-1, shift: false, clock: clock)
    return true
  }
}

final class PomodoroClock: NSView {
  let model: PomodoroTimer
  let readout = PomodoroReadout(), dial = PomodoroDial()
  private var visual: CGFloat = 25, target: CGFloat = 25
  private var animation: Timer?
  private var last: TimeInterval = 0
  override var isFlipped: Bool { true }
  init(_ model: PomodoroTimer) {
    self.model = model
    super.init(frame: .zero)
    readout.isBordered = false
    readout.target = self
    readout.action = #selector(play)
    readout.setAccessibilityLabel(NativeLanguage.text("开始或暂停"))
    dial.clock = self
    dial.setAccessibilityElement(true)
    dial.setAccessibilityRole(.slider)
    dial.setAccessibilityLabel(NativeLanguage.text("专注时长"))
    dial.setAccessibilityMinValue(1)
    dial.setAccessibilityMaxValue(60)
    addSubview(readout)
    addSubview(dial)
    refresh()
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc private func play() { model.mainAction() }
  override func layout() {
    super.layout()
    let w = bounds.width
    let h = bounds.height
    readout.frame = NSRect(x: w * 0.28, y: h * 0.367, width: w * 0.44, height: h * 0.203)
    dial.frame = NSRect(x: w * 0.127, y: h * 0.676, width: w * 0.746, height: h * 0.24)
  }
  func refresh() {
    readout.setAccessibilityLabel(NativeLanguage.text("开始或暂停"))
    dial.setAccessibilityLabel(NativeLanguage.text("专注时长"))
    animation?.invalidate()
    animation = nil
    visual = model.dialMinutes
    readout.title = model.readout
    readout.needsDisplay = true
    dial.setAccessibilityValue(model.workMinutes)
    dial.setAccessibilityEnabled(model.canAdjust)
    window?.invalidateCursorRects(for: dial)
    needsDisplay = true
  }
  func adjust(_ value: CGFloat, commit: Bool) {
    target = max(1, min(60, value))
    model.durations(
      work: Int(target.rounded()), rest: model.breakMinutes, commit: commit, dial: true)
    readout.title = String(format: "%02d:00", model.workMinutes)
    dial.setAccessibilityValue(model.workMinutes)
    if commit || animation != nil { return }
    last = ProcessInfo.processInfo.systemUptime - 0.016
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] t in
      guard let self else {
        t.invalidate()
        return
      }
      let now = ProcessInfo.processInfo.systemUptime
      self.visual += (self.target - self.visual) * (1 - exp(-min(0.2, now - self.last) / 0.105))
      self.last = now
      if abs(self.target - self.visual) < 0.001 {
        self.visual = self.target
        t.invalidate()
        self.animation = nil
      }
      self.needsDisplay = true
    }
    animation = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  override func draw(_ rect: NSRect) {
    guard let cg = NSGraphicsContext.current?.cgContext else { return }
    cg.saveGState()
    defer { cg.restoreGState() }
    cg.scaleBy(x: bounds.width / 552, y: bounds.height / 424)
    let canvas = NSRect(x: 0, y: 0, width: 552, height: 424)
    TomatoArt.shell?.draw(
      in: canvas, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
    )
    cg.beginTransparencyLayer(auxiliaryInfo: nil)
    for m in 0..<60 {
      let a =
        ((CGFloat(m) - visual + 90).truncatingRemainder(dividingBy: 60) - 30) * CGFloat.pi / 30
      let front = cos(a)
      let s = sin(a)
      let major = m % 5 == 0
      guard front >= 0.31 else { continue }
      let x = 276 + 203 * s
      let y = TomatoArt.height(x) + 2.7
      let len = (major ? 25 : 12.5) * (0.58 + 0.42 * front)
      let isolation = 1 - max(0, min(1, (abs(a) - 0.032) / 0.070))
      let start =
        major ? isolation * isolation * (3 - 2 * isolation) * max(0, min(0.83, (314 - y) / len)) : 0
      let alpha = (0.60 + 0.36 * front) * max(0, min(1, (front - 0.31) / 0.25))
      for shadow in [true, false] {
        cg.beginPath()
        for j in 0...8 {
          let t = start + (1 - start) * CGFloat(j) / 8
          let p = CGPoint(
            x: 276 + (x - 276) * (1 - (0.017 + 0.026 * (1 - front)) * t * t) + (shadow ? 0.55 : 0),
            y: y + len * t + 2 * abs(s) * t * t + (shadow ? 0.75 : 0))
          if j == 0 { cg.move(to: p) } else { cg.addLine(to: p) }
        }
        cg.setLineCap(.round)
        cg.setLineWidth(major ? (shadow ? 2.4 : 1.5) : (shadow ? 1.7 : 1.05))
        cg.setStrokeColor(
          tomatoColor(shadow ? 0x8c291b : major ? 0xffdfc7 : 0xf6c4ae, alpha).cgColor)
        cg.strokePath()
      }
      if major && front >= 0.465 {
        cg.saveGState()
        cg.translateBy(x: 276 + (x - 276) * 0.936, y: y + len + 19 * (0.84 + 0.16 * front))
        cg.rotate(by: -s * 0.046)
        cg.scaleBy(x: 0.5 + 0.5 * front, y: 0.82 + 0.18 * front)
        cg.setShadow(
          offset: .init(width: 0, height: -1.1), blur: 1.3, color: tomatoColor(0x6b170b).cgColor)
        let label = NSAttributedString(
          string: m == 0 && visual >= 0.55 ? "60" : String(m),
          attributes: [
            .font: NSFont.systemFont(ofSize: 17),
            .foregroundColor: tomatoColor(0xffdbc4, 0.95 * max(0, min(1, (front - 0.455) / 0.28))),
          ])
        label.draw(at: .init(x: -label.size().width / 2, y: -label.size().height / 2))
        cg.restoreGState()
      }
    }
    TomatoArt.mask?.draw(
      in: canvas, from: .zero, operation: .destinationIn, fraction: 1, respectFlipped: true,
      hints: nil)
    cg.endTransparencyLayer()
    let p = CGMutablePath()
    p.move(to: .init(x: 268.9, y: 279.5))
    p.addQuadCurve(to: .init(x: 272.2, y: 277.2), control: .init(x: 269.6, y: 277.6))
    p.addQuadCurve(to: .init(x: 279.8, y: 277.2), control: .init(x: 276, y: 276.6))
    p.addQuadCurve(to: .init(x: 283.1, y: 279.5), control: .init(x: 282.4, y: 277.6))
    p.addLine(to: .init(x: 282.4, y: 285.2))
    p.addLine(to: .init(x: 277.4, y: 308.2))
    p.addQuadCurve(to: .init(x: 275.1, y: 308.2), control: .init(x: 276.2, y: 310.7))
    p.addLine(to: .init(x: 269.6, y: 285.2))
    p.closeSubpath()
    cg.saveGState()
    cg.setShadow(
      offset: .init(width: 0, height: -1.2), blur: 1.8, color: tomatoColor(0x24100b, 0.45).cgColor)
    cg.addPath(p)
    cg.setFillColor(tomatoColor(0x766d66).cgColor)
    cg.fillPath()
    cg.restoreGState()
    cg.saveGState()
    cg.addPath(p)
    cg.clip()
    let colors = [0x766d66, 0xd0d0c9, 0xfffef9, 0xe8e8e2, 0xa4a39d, 0xf0f1eb, 0x645c57].map {
      tomatoColor($0).cgColor
    }
    if let gradient = CGGradient(
      colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray,
      locations: [0, 0.13, 0.28, 0.49, 0.72, 0.89, 1])
    {
      cg.drawLinearGradient(
        gradient, start: .init(x: 268.5, y: 0), end: .init(x: 283, y: 0),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    cg.restoreGState()
    cg.addPath(p)
    cg.setLineWidth(0.62)
    cg.setStrokeColor(tomatoColor(0x695f57).cgColor)
    cg.strokePath()
    cg.move(to: .init(x: 271, y: 280))
    cg.addQuadCurve(to: .init(x: 280.6, y: 280), control: .init(x: 276, y: 278.4))
    cg.setLineWidth(0.85)
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
    cg.strokePath()
    cg.move(to: .init(x: 273, y: 284))
    cg.addLine(to: .init(x: 275.8, y: 304.8))
    cg.setLineWidth(0.55)
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.42).cgColor)
    cg.strokePath()
  }
}
