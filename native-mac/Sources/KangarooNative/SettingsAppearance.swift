import AppKit
import KangarooCore

final class SettingsCategoryButton: ThemedButton {
  override var acceptsFirstResponder: Bool { isEnabled }
  override func keyDown(with event: NSEvent) {
    if [125, 126].contains(event.keyCode),
      event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
      let group = superview as? NSStackView {
      let next = tag + (event.keyCode == 125 ? 1 : -1)
      guard let button = group.arrangedSubviews.first(where: { $0.tag == next }) as? SettingsCategoryButton else { return }
      window?.makeFirstResponder(button)
      button.performClick(nil)
      return
    }
    super.keyDown(with: event)
  }
  private var hovered = false { didSet { needsDisplay = true } }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }

  override func draw(_ dirtyRect: NSRect) {
    defer { drawKeyboardFocus(radius: 6) }
    let selected = state == .on
    let accent = NativeTheme.color("accent-strong")
    if selected || hovered || isHighlighted {
      let fill = selected ? NativeTheme.color("native-row-active") : NativeTheme.color("top-hover")
      fill.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    }
    let color = selected ? NativeTheme.color("text") : NativeTheme.color("text-soft")
    let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
      .applying(.init(hierarchicalColor: selected ? accent : color))
    if let symbol = image?.withSymbolConfiguration(config) {
      let ratio = min(1, 17 / max(symbol.size.width, symbol.size.height))
      let w = symbol.size.width * ratio, h = symbol.size.height * ratio
      symbol.draw(in: NSRect(x: 20 - w / 2, y: bounds.midY - h / 2, width: w, height: h),
        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 13, weight: selected ? .semibold : .regular),
      .foregroundColor: color, .paragraphStyle: style,
    ]
    let height = ceil((title as NSString).size(withAttributes: attributes).height)
    (title as NSString).draw(in: NSRect(x: 38, y: floor(bounds.midY - height / 2),
      width: bounds.width - 44, height: height + 1), withAttributes: attributes)
  }
}

/// Preview pending appearance settings without applying them to open documents.
final class SettingsThemePreview: NSView {
  var calendarAppearance = CalendarEventAppearance() { didSet { needsDisplay = true } }
  var palette = NativeTheme.current { didSet { needsDisplay = true } }
  var title = "" { didSet { needsDisplay = true } }
  var font = NSFont.systemFont(ofSize: 14) { didSet { needsDisplay = true } }
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    let frame = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
    NSGraphicsContext.saveGraphicsState()
    frame.addClip()
    palette.color("editor-bg-start").setFill()
    bounds.fill()
    palette.color("sidebar-bg-start").setFill()
    NSRect(x: 0, y: 0, width: 88, height: bounds.height).fill()
    func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: NSColor) {
      color.setFill()
      NSBezierPath(roundedRect: .init(x: x, y: y, width: width, height: height), xRadius: 3, yRadius: 3).fill()
    }
    bar(10, 12, 68, 17, palette.color("native-row-active"))
    bar(16, 18, 37, 5, palette.color("accent-strong"))
    bar(16, 40, 52, 5, palette.color("text-muted").withAlphaComponent(0.45))
    bar(16, 57, 44, 5, palette.color("text-muted").withAlphaComponent(0.45))
    (title as NSString).draw(at: NSPoint(x: 106, y: 13),
      withAttributes: [.font: font, .foregroundColor: palette.color("editor-text")])
    let samples = NativeLanguage.current == "en"
      ? ["09:00  Meeting", "13:30  Review", "16:00  Reading"]
      : ["09:00  会议", "13:30  评审", "16:00  阅读"]
    let width = floor((bounds.width - 136) / 3)
    for (index, label) in samples.enumerated() {
      let x = 106 + CGFloat(index) * (width + 7)
      let tint = RichText.color(WorkspaceTodo.calendarColors[index])!
      let colors = calendarAppearance.colors(for: tint, checked: false, palette: palette)
      bar(x, 41, width, 26, colors.surface)
      bar(x, 41, 3, 26, tint)
      (label as NSString).draw(at: .init(x: x + 10, y: 47), withAttributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium), .foregroundColor: colors.ink])
    }
    NSGraphicsContext.restoreGraphicsState()
    NativeTheme.color("button-border").setStroke()
    frame.stroke()
  }
}
