import AppKit
import CoreText
import KangarooCore

struct EditorHeadingStyle {
  static let textInset: CGFloat = 16
  let level: Int
  let size: CGFloat

  let scale: CGFloat

  init?(_ node: JSONValue, baseSize: CGFloat = 16) {
    scale = baseSize / 16
    guard node.type == "heading" else { return nil }
    level = min(6, max(1, node["attrs"]["level"].int))
    size = [32, 24.8, 20.8, 16, 13.28, 10.72][level - 1] * scale
  }

  var marginBefore: CGFloat { floor(size * 1.15 * 128) / 128 }
  var marginAfter: CGFloat { floor(size * 0.55 * 128) / 128 }
  var tracking: CGFloat { -0.02 * size }

  // Apple Color Emoji uses discrete bitmap sizes. These point sizes match
  // v3's glyphs, with half-point advances for the two smallest headings.
  var emojiSize: CGFloat { [32, 24, 16, 12.25, 10, 8.25][level - 1] * scale }
  var emojiAdvance: CGFloat { [32, 25, 21, 16, 13.5, 11.5][level - 1] * scale }

  func drawLabel() {
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 9, weight: .bold), .kern: 0.18,
      .foregroundColor: NativeTheme.color("text-muted").withAlphaComponent(0.7),
    ]
    (("H" + String(level)) as NSString).draw(at: .init(x: 0, y: 0.5), withAttributes: attributes)
  }
}

/// The editor preserves spaces at soft line endings. AppKit normally lets a
/// trailing space hang outside the fragment, fitting an extra word on that line.
final class EditorTextTypesetter: NSATSTypesetter {
  private var lineStart = 0

  override func beginLine(withGlyphAt glyphIndex: Int) {
    super.beginLine(withGlyphAt: glyphIndex)
    lineStart = layoutManager?.characterIndexForGlyph(at: glyphIndex) ?? 0
  }

  override func shouldBreakLine(byWordBeforeCharacterAt index: Int) -> Bool {
    guard super.shouldBreakLine(byWordBeforeCharacterAt: index) else { return false }
    guard index > lineStart, let storage = layoutManager?.textStorage, let container = currentTextContainer else {
      return true
    }
    let last = (storage.string as NSString).character(at: index - 1)
    guard last == 32 || last == 9 else { return true }
    let slice = storage.attributedSubstring(from: NSRange(location: lineStart, length: index - lineStart))
    let line = CTLineCreateWithAttributedString(slice)
    let style = storage.attribute(.paragraphStyle, at: lineStart, effectiveRange: nil) as? NSParagraphStyle
    return CTLineGetTypographicBounds(line, nil, nil, nil) <= container.size.width - (style?.headIndent ?? 0)
  }
}

extension NativeApp {
  func renderDocumentBlocks(_ nodes: [JSONValue]) {
    renderBlockRange(nodes, indices: nodes.indices, into: blocks)
  }

  func renderBlockRange(_ nodes: [JSONValue], indices: Range<Int>, into stack: NSStackView) {
    // Cards take much more vertical space than text. In mixed notes even
    // short runs between them can be several screens below the first page.
    let mixed = stack === blocks && nodes.count >= 48
      && nodes.lazy.filter { MediaEditing.types.contains($0.type) }.prefix(10).count == 10
    var previous: NSView?
    var marginAfter: CGFloat = stack.spacing
    var index = indices.lowerBound
    while index < indices.upperBound {
      let start = index
      let deferRun = mixed && start >= 18 && (mediaViews.count >= 4 || start >= 48)
      if deferRun || (stack === blocks && nodes.count >= 256) {
        // Smaller batches bound TextKit work on a scrolling frame. Keep the
        // number of layout placeholders in check for very large documents.
        let batch = nodes.count > 4800 ? 24 : 18
        while index < indices.upperBound && index < start + batch
          && ["paragraph", "heading"].contains(nodes[index].type) { index += 1 }
      }
      if index - start >= (deferRun ? 1 : 6) {
        addParagraphPage(start..<index, nodes: nodes, mountImmediately: !deferRun && start < 48)
      } else {
        index = start + 1
        let count = stack.arrangedSubviews.count
        render(nodes[start], path: [start], into: stack)
        guard stack.arrangedSubviews.count > count else { continue }
      }
      guard let last = stack.arrangedSubviews.last else { continue }
      let base = CGFloat(typography.editorFontSize)
      if let previous {
        let before = EditorHeadingStyle(nodes[start], baseSize: base)?.marginBefore ?? 0
        stack.setCustomSpacing(max(marginAfter, before), after: previous)
      }
      previous = last
      marginAfter = last is MediaCardRow ? stack.customSpacing(after: last)
        : EditorHeadingStyle(nodes[index - 1], baseSize: base)?.marginAfter ?? stack.spacing
    }
  }
}
