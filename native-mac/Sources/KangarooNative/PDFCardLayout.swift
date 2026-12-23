import AppKit

/// PDF previews use the editor's character width for the outer inset. Only the
/// first page establishes the aspect ratio; the header has its own fixed line.
struct PDFCardLayout {
  static let characterWidth = ("0" as NSString).size(withAttributes: [.font: NSFont(name: "Menlo", size: 16) ?? NSFont.monospacedSystemFont(ofSize: 16, weight: .regular)]).width
  // CSS color-mix interpolates premultiplied sRGB components.
  static func mix(_ a: NSColor, _ b: NSColor, fraction: CGFloat) -> NSColor {
    let lhs = a.usingColorSpace(.sRGB)!, rhs = b.usingColorSpace(.sRGB)!
    let left = (1 - fraction) * lhs.alphaComponent, right = fraction * rhs.alphaComponent
    let alpha = left + right
    guard alpha > 0 else { return .clear }
    func channel(_ x: CGFloat, _ y: CGFloat) -> CGFloat { (x * left + y * right) / alpha }
    return NSColor(srgbRed: channel(lhs.redComponent, rhs.redComponent),
      green: channel(lhs.greenComponent, rhs.greenComponent), blue: channel(lhs.blueComponent, rhs.blueComponent), alpha: alpha)
  }

  let shell: NSRect
  let header: NSRect
  let preview: NSRect
  let icon: NSRect
  let title: NSRect
  let badge: NSRect
  let handle: NSRect

  static func shellInset(_ width: CGFloat) -> CGFloat {
    min(width / 2, floor(characterWidth * 0.75 * 64) / 64)
  }

  init(width: CGFloat, aspect: CGFloat) {
    let inset = Self.shellInset(width)
    let inside = max(0, width - 2 * inset - 2)
    let headerHeight: CGFloat = 37.46875
    let pageHeight = inside / max(0.1, aspect)
    shell = NSRect(x: inset, y: 0, width: max(0, width - 2 * inset), height: 2 + headerHeight + pageHeight)
    header = NSRect(x: shell.minX + 1, y: 1, width: inside, height: headerHeight)
    preview = NSRect(x: header.minX, y: header.maxY, width: inside, height: pageHeight)
    icon = NSRect(x: header.minX + 12.48, y: header.midY - 8.5, width: 16, height: 16)
    badge = NSRect(x: header.maxX - 12.48 - 33.47, y: header.midY - 9.14, width: 33.47, height: 17.28)
    title = NSRect(x: icon.maxX + 8, y: header.midY - 10.1,
      width: max(0, badge.minX - icon.maxX - 16), height: 19.2)
    handle = NSRect(x: shell.maxX - 7, y: shell.maxY - 7, width: 16, height: 16)
  }
}

/// Draw outside the card without enlarging the row or intercepting text selection.
final class PDFSelectionRing: NSView {
  static let outset: CGFloat = 4

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    let shell = bounds.insetBy(dx: PDFCardLayout.shellInset(bounds.width), dy: Self.outset)
    guard shell.width > 0, shell.height > 0 else { return }
    let accent = NativeTheme.color("accent")
    func stroke(offset: CGFloat, width: CGFloat, opacity: CGFloat) {
      let radius = 14 + offset
      let path = NSBezierPath(roundedRect: shell.insetBy(dx: -offset, dy: -offset),
        xRadius: radius, yRadius: radius)
      accent.withAlphaComponent(accent.alphaComponent * opacity).setStroke()
      path.lineWidth = width
      path.stroke()
    }
    // The 3pt shadow overlaps the inner half of the 2pt outline.
    stroke(offset: 1.5, width: 3, opacity: 0.18)
    stroke(offset: 3, width: 2, opacity: 0.55)
  }
}

final class MediaCardRow: NSView {
  private var pdfTop: NSLayoutConstraint?
  func setFirst(_ first: Bool) {
    let margin: CGFloat = first ? 3.2 : 0
    if let pdfTop, pdfTop.constant != margin { pdfTop.constant = margin }
  }

  override var isFlipped: Bool { true }
  init(card: NativeMediaCard, parent: NSStackView, position: MediaPosition, characterWidth: CGFloat, index: Int? = nil) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    let slot = index ?? parent.arrangedSubviews.count
    let top = card.topAnchor.constraint(equalTo: topAnchor)
    if card.kind == "pdf" { pdfTop = top; setFirst(slot == 0) }
    parent.insertArrangedSubview(self, at: slot)
    addSubview(card)
    let alignment: NSLayoutConstraint
    switch position.position {
    case "left": alignment = card.leadingAnchor.constraint(equalTo: leadingAnchor)
    case "center": alignment = card.centerXAnchor.constraint(equalTo: centerXAnchor)
    case "right": alignment = card.trailingAnchor.constraint(equalTo: trailingAnchor)
    default:
      alignment = card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: characterWidth * position.leftOffset)
    }
    alignment.priority = .init(999)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalTo: parent.widthAnchor, constant: -(parent.edgeInsets.left + parent.edgeInsets.right)),
      alignment, card.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
      card.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
      top,
      bottomAnchor.constraint(equalTo: card.bottomAnchor),
    ])
    parent.setCustomSpacing(card.kind == "pdf" ? max(parent.spacing, 7.2) : parent.spacing, after: self)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }
}
