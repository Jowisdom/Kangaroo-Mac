import AppKit

/// Markers belong to the first visual line, even when an item wraps or contains attachments.
final class ListMarkerLane: NSView {
  let marker: NSView
  private(set) weak var text: BlockTextView?
  private var firstLineCenter: NSLayoutConstraint?
  init(_ marker: NSView, allowsOverhang: Bool = false) {
    self.marker = marker
    super.init(frame: .zero)
    addSubview(marker)
    marker.translatesAutoresizingMaskIntoConstraints = false
    let width: NSLayoutConstraint
    if allowsOverhang {
      clipsToBounds = false
      width = marker.widthAnchor.constraint(greaterThanOrEqualTo: widthAnchor)
    } else {
      width = marker is NSTextField ? marker.widthAnchor.constraint(equalTo: widthAnchor)
        : marker.widthAnchor.constraint(equalToConstant: 20)
    }
    NSLayoutConstraint.activate([
      width,
      marker.heightAnchor.constraint(equalToConstant: 20),
      allowsOverhang ? marker.trailingAnchor.constraint(equalTo: trailingAnchor)
        : marker.centerXAnchor.constraint(equalTo: centerXAnchor),
    ])
  }
  required init?(coder: NSCoder) { fatalError() }
  func align(to text: BlockTextView?) {
    self.text = text
    text?.listMarkerLane = self
    let constraint = marker.centerYAnchor.constraint(equalTo: text?.topAnchor ?? topAnchor)
    firstLineCenter = constraint
    updateFirstLine()
    constraint.isActive = true
  }
  func updateFirstLine() {
    let center = text?.visualLines().first?.rect.midY ?? 15
    if let firstLineCenter, abs(firstLineCenter.constant - center) > 0.01 {
      firstLineCenter.constant = center
    }
  }
}

final class NativeTaskCheckbox: NSButton {
  private var hovered = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    setButtonType(.switch)
    isBordered = false
    focusRingType = .none
  }
  required init?(coder: NSCoder) { fatalError() }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
  override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
  override func becomeFirstResponder() -> Bool {
    needsDisplay = true
    return super.becomeFirstResponder()
  }
  override func resignFirstResponder() -> Bool {
    needsDisplay = true
    return super.resignFirstResponder()
  }
  override func draw(_ dirtyRect: NSRect) {
    let accent = NativeTheme.color("accent-strong")
    let checked = state == .on
    let focused = window?.firstResponder === self
    let canHighlight = isEnabled && (hovered || focused)
    let box = NSBezierPath(roundedRect: NSRect(x: bounds.midX - 7, y: bounds.midY - 7,
      width: 14, height: 14), xRadius: 3.5, yRadius: 3.5)
    let fill = checked ? accent : canHighlight ? accent.withAlphaComponent(0.10) : .clear
    let edge = checked || canHighlight ? accent : NativeTheme.color("text-soft").withAlphaComponent(0.65)
    let opacity: CGFloat = isEnabled ? 1 : 0.55
    fill.withAlphaComponent(fill.alphaComponent * opacity).setFill()
    box.fill()
    edge.withAlphaComponent(edge.alphaComponent * opacity).setStroke()
    box.lineWidth = focused ? 1.7 : 1
    box.stroke()
    if checked {
      let checkmark = NSBezierPath()
      checkmark.lineWidth = 1.5
      checkmark.lineCapStyle = .round
      checkmark.lineJoinStyle = .round
      checkmark.move(to: NSPoint(x: bounds.midX - 3.3, y: bounds.midY))
      let up: CGFloat = isFlipped ? -1 : 1
      checkmark.line(to: NSPoint(x: bounds.midX - 1, y: bounds.midY - 2.3 * up))
      checkmark.line(to: NSPoint(x: bounds.midX + 3.6, y: bounds.midY + 2.7 * up))
      NativeTheme.contrastingInk(for: accent).setStroke()
      checkmark.stroke()
    }
  }
}

final class ListBulletMark: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    NativeTheme.color("text-soft").setFill()
    NSBezierPath(ovalIn: NSRect(x: bounds.midX - 2, y: bounds.midY - 2, width: 4, height: 4)).fill()
  }
}

final class NativeQuoteStack: NSStackView {
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    let tint = NativeTheme.color("accent-strong")
    tint.withAlphaComponent(0.06).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    tint.withAlphaComponent(0.72).setFill()
    NSBezierPath(roundedRect: NSRect(x: 0, y: 2, width: 2, height: max(0, bounds.height - 4)),
      xRadius: 1, yRadius: 1).fill()
  }
}

final class NativeCodeScrollView: NSScrollView {
  let text: BlockTextView
  private var measuredHeight: CGFloat = 0
  private let outline = CALayer()
  init(text: BlockTextView) {
    self.text = text
    super.init(frame: .zero)
    documentView = text
    hasHorizontalScroller = true
    hasVerticalScroller = false
    autohidesScrollers = true
    scrollerStyle = .overlay
    drawsBackground = true
    wantsLayer = true
    layer?.cornerRadius = 14
    updateColors()
    text.textContainerInset = NSSize(width: 18, height: 16)
    text.isHorizontallyResizable = true
    text.textContainer?.widthTracksTextView = false
    text.textContainer?.containerSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
  }
  required init?(coder: NSCoder) { fatalError() }
  private func updateColors() {
    backgroundColor = NativeTheme.color("native-code-bg")
    contentView.backgroundColor = backgroundColor
    layer?.backgroundColor = backgroundColor.cgColor
    outline.cornerRadius = 14
    outline.borderWidth = 1
    outline.borderColor = NativeTheme.color("button-border").cgColor
    outline.zPosition = 1
    if outline.superlayer !== layer { layer?.addSublayer(outline) }
    layer?.masksToBounds = true
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
  }
  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: text.intrinsicContentSize.height)
  }
  func updateTextSize() {
    let width = max(contentView.bounds.width, ceil(text.attributedString().size().width) + 2 * text.textContainerInset.width + 8)
    let height = text.intrinsicContentSize.height
    if text.frame.size != NSSize(width: width, height: height) {
      text.setFrameSize(NSSize(width: width, height: height))
    }
    if height != measuredHeight {
      measuredHeight = height
      invalidateIntrinsicContentSize()
    }
  }
  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    outline.frame = bounds
    CATransaction.commit()
    updateTextSize()
  }
}
