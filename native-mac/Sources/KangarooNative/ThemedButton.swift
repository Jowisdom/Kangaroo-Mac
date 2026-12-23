import AppKit

/// Borderless controls own their focus artwork. AppKit's default mask can trace
/// the opaque pixels of a template image, leaving a blue halo around the glyph.
class ThemedButton: NSButton {
  var keyboardFocus = false {
    didSet { needsDisplay = true }
  }
  var showsKeyboardFocus: Bool { keyboardFocus && window?.firstResponder === self }

  override init(frame: NSRect) {
    super.init(frame: frame)
    focusRingType = .none
  }
  required init?(coder: NSCoder) { fatalError() }

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    switch window?.currentEvent?.type {
    case .leftMouseDown, .leftMouseDragged, .leftMouseUp: keyboardFocus = false
    default: keyboardFocus = true
    }
    return true
  }
  override func resignFirstResponder() -> Bool {
    guard super.resignFirstResponder() else { return false }
    keyboardFocus = false
    return true
  }
  // A click on the current keyboard target does not call becomeFirstResponder again.
  override func mouseDown(with event: NSEvent) {
    keyboardFocus = false
    super.mouseDown(with: event)
  }
  override func keyDown(with event: NSEvent) {
    keyboardFocus = true
    super.keyDown(with: event)
  }

  func drawKeyboardFocus(radius: CGFloat = 5) {
    guard showsKeyboardFocus else { return }
    let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius)
    ring.lineWidth = 2
    NativeTheme.color("accent-strong").setStroke()
    ring.stroke()
  }
}

/// Plain image and text buttons use AppKit's content drawing with a full-button outline.
class BorderlessButton: ThemedButton {
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    drawKeyboardFocus()
  }
}
