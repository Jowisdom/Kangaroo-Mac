import AppKit

/// The document surface sits between the scrolling canvas and the block stack.
/// Its minimum height fills an empty editor without stretching the first paragraph.
final class EditorPage: NSView {
  override var isFlipped: Bool { true }
  private var targetWidth: NSLayoutConstraint?
  private var widthPercent: CGFloat?
  private var bodyBottom: NSLayoutConstraint?
  private var editBottom: NSLayoutConstraint?

  // Deleting a line at the bottom should consume the vacated space as padding
  // instead of clamping the scroll origin and moving every remaining line.
  func retainVisibleBottom(_ y: CGFloat) { editBottom?.constant = y }

  func trimVisibleBottom(_ y: CGFloat) {
    if let editBottom, editBottom.constant > y { editBottom.constant = max(0, y) }
  }

  func install(blocks: NSStackView, on canvas: EditorCanvasView, in scroll: NSScrollView) {
    translatesAutoresizingMaskIntoConstraints = false
    canvas.addSubview(self)
    editBottom = canvas.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
    editBottom?.isActive = true
    attach(blocks)
    let maximumWidth = widthAnchor.constraint(lessThanOrEqualTo: canvas.widthAnchor, constant: -40)
    maximumWidth.priority = .init(999)
    let preferredHeight = heightAnchor.constraint(equalToConstant: 0)
    preferredHeight.priority = .fittingSizeCompression
    NSLayoutConstraint.activate([
      maximumWidth, preferredHeight,
      widthAnchor.constraint(lessThanOrEqualTo: canvas.widthAnchor),
      centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
      topAnchor.constraint(equalTo: canvas.topAnchor, constant: 16),
      canvas.bottomAnchor.constraint(equalTo: bottomAnchor, constant: 64),
      canvas.heightAnchor.constraint(greaterThanOrEqualTo: scroll.contentView.heightAnchor),
    ])
  }

  func attach(_ blocks: NSStackView) {
    // Only the active stack determines the scrollable height.
    bodyBottom?.isActive = false
    if blocks.superview == nil {
      installStack(blocks)
    }
    blocks.isHidden = false
    bodyBottom = bottomAnchor.constraint(greaterThanOrEqualTo: blocks.bottomAnchor)
    bodyBottom?.isActive = true
  }

  private func installStack(_ blocks: NSStackView) {
    blocks.translatesAutoresizingMaskIntoConstraints = false
    addSubview(blocks)
    let bodyWidth = blocks.widthAnchor.constraint(equalTo: widthAnchor)
    bodyWidth.priority = .init(999)
    let bodyTop = blocks.topAnchor.constraint(equalTo: topAnchor)
    NSLayoutConstraint.activate([
      bodyWidth, bodyTop,
      blocks.centerXAnchor.constraint(equalTo: centerXAnchor),
    ])
  }

  func apply(widthPercent percent: CGFloat) {
    guard percent != widthPercent, let canvas = superview else { return }
    widthPercent = percent
    let ratio = percent / 100
    targetWidth?.isActive = false
    let ideal = widthAnchor.constraint(equalTo: canvas.widthAnchor, multiplier: ratio,
      constant: -40 * ratio)
    ideal.priority = .init(998)
    ideal.isActive = true
    targetWidth = ideal
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  static func makeBlocks() -> NSStackView {
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 4
    stack.edgeInsets = .init()
    stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
    return stack
  }
}
