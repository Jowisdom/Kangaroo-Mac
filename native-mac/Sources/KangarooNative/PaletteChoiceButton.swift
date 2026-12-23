import AppKit

// NSButton clips its drawing to its cell. The grid paints the CSS outline in the gutter.
final class PaletteCanvas: NSView {
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    NativeTheme.color("accent").setStroke()
    for case let button as PaletteChoiceButton in subviews where button.color != nil
      && (button.hovered || button.state == .on) && window?.firstResponder !== button {
      let ring = NSBezierPath(roundedRect: button.frame.insetBy(dx: -2, dy: -2), xRadius: 9, yRadius: 9)
      ring.lineWidth = 2
      ring.stroke()
    }
  }
}

final class PaletteChoiceButton: PopoverActionButton {
  var color: NSColor?
  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    superview?.needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    superview?.needsDisplay = true
  }
  override func becomeFirstResponder() -> Bool {
    superview?.needsDisplay = true
    return super.becomeFirstResponder()
  }
  override func resignFirstResponder() -> Bool {
    superview?.needsDisplay = true
    return super.resignFirstResponder()
  }

  override func draw(_ dirtyRect: NSRect) {
    let focus = window?.firstResponder === self
    if let color {
      let face = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6.5, yRadius: 6.5)
      let hover = NativeTheme.color("sidebar-tab-active-start")
      (hovered ? hover.withAlphaComponent(hover.alphaComponent * 0.16) : NativeTheme.color("menu-bg")).setFill()
      face.fill()
      NativeTheme.color("button-border").setStroke()
      face.stroke()
      let chip = NSBezierPath(ovalIn: bounds.insetBy(dx: 6, dy: 6))
      color.setFill()
      chip.fill()
      NSColor(srgbRed: 127/255, green: 127/255, blue: 127/255, alpha: 0.45).setStroke()
      NSBezierPath(ovalIn: bounds.insetBy(dx: 6.5, dy: 6.5)).stroke()
    } else {
      if hovered {
        NativeTheme.color("panel-hover").setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
      }
      let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 12),
        .foregroundColor: NativeTheme.color("text")])
      text.draw(at: .init(x: 11, y: (bounds.height - text.size().height) / 2))
    }
    if focus {
      let inset: CGFloat = 1
      NativeTheme.color("accent").setStroke()
      let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 7 - inset, yRadius: 7 - inset)
      ring.lineWidth = 2
      ring.stroke()
    }
  }
}
