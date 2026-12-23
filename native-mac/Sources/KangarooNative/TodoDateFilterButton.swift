import AppKit

final class TodoDateFilterButton: ThemedButton {
  override var acceptsFirstResponder: Bool { isEnabled }
  let filter: TodoDateFilter
  var count = 0
  private var hover = false

  init(_ filter: TodoDateFilter, target: AnyObject, action: Selector) {
    self.filter = filter
    super.init(frame: .zero)
    self.target = target
    self.action = action
    isBordered = false
    image = NSImage(systemSymbolName: filter.symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    setAccessibilityRole(.button)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(.init(rect: .zero, options: [.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
  override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }

  func update(count: Int, selected: Bool) {
    self.count = count
    state = selected ? .on : .off
    let name = filter.label + " " + String(count)
    title = name
    setAccessibilityLabel(name)
    setAccessibilityValue(selected ? 1 : 0)
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    defer { drawKeyboardFocus() }
    let selected = state == .on
    let ink = NativeTheme.color(selected ? "right-text" : "right-text-soft")
    let accent = NativeTheme.color("accent-strong")
    if selected || hover || isHighlighted {
      NativeTheme.color("accent").withAlphaComponent(selected ? 0.18 : 0.10).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }
    let font = NSFont.systemFont(ofSize: 13, weight: selected ? .semibold : .regular)
    let labelStyle: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
    let label = filter.label as NSString
    let box = NSRect(x: 6, y: floor(bounds.midY - 7), width: 14, height: 14)
    if let image = image?.copy() as? NSImage {
      let colored = NSImage(size: box.size, flipped: false) { rect in
        image.draw(in: rect)
        (selected ? accent : ink).setFill()
        rect.fill(using: .sourceAtop)
        return true
      }
      colored.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    label.draw(at: NSPoint(x: box.maxX + 6, y: floor(bounds.midY - label.size(withAttributes: labelStyle).height/2)), withAttributes: labelStyle)
    let digits = String(count) as NSString
    let digitStyle: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11),
      .foregroundColor: selected ? NativeTheme.contrastingInk(for: accent) : ink]
    let size = digits.size(withAttributes: digitStyle)
    let width = max(18, ceil(size.width) + 8)
    let badge = NSRect(x: bounds.maxX - 6 - width, y: floor(bounds.midY - 9), width: width, height: 18)
    (selected ? accent : ink.withAlphaComponent(0.08)).setFill()
    NSBezierPath(roundedRect: badge, xRadius: 9, yRadius: 9).fill()
    digits.draw(at: .init(x: floor(badge.midX - size.width/2), y: floor(badge.midY - size.height/2)), withAttributes: digitStyle)
  }
}
