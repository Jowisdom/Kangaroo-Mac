import AppKit
import KangarooCore

extension NSAttributedString.Key {
  static let sourceNode = NSAttributedString.Key("KangarooSourceNode")
}

enum RichText {
  static func font(for block: JSONValue) -> NSFont {
    if block.type == "codeBlock" { return .monospacedSystemFont(ofSize: 14, weight: .regular) }
    if block.type == "heading" {
      return .systemFont(
        ofSize: [30.0, 26, 23, 20, 18, 16][min(5, max(0, block["attrs"]["level"].int - 1))],
        weight: .semibold)
    }
    return .systemFont(ofSize: 16)
  }
  static func attributes(_ node: JSONValue, font: NSFont, baseColor: NSColor? = nil) -> [NSAttributedString.Key: Any] {
    var a: [NSAttributedString.Key: Any] = [
      .font: font, .foregroundColor: baseColor ?? NativeTheme.color("editor-text"),
    ]
    a[.sourceNode] = try? node.encoded()
    for mark in node["marks"].array {
      switch mark.type {
      case "bold":
        a[.font] = NSFontManager.shared.convert(a[.font] as! NSFont, toHaveTrait: .boldFontMask)
      case "italic":
        a[.font] = NSFontManager.shared.convert(a[.font] as! NSFont, toHaveTrait: .italicFontMask)
      case "code":
        a[.font] = NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
        a[.backgroundColor] = NativeTheme.color("native-inline-code-bg")
        a[.foregroundColor] = NativeTheme.color("syntax-code")
      case "underline": a[.underlineStyle] = NSUnderlineStyle.single.rawValue
      case "strike": a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
      case "textColor":
        a[.foregroundColor] =
          color(mark["attrs"]["color"].string) ?? NativeTheme.color("editor-text")
      case "textHighlight":
        a[.backgroundColor] = color(mark["attrs"]["color"].string)?.withAlphaComponent(0.32)
      case "link":
        a[.link] = mark["attrs"]["href"].string
        if !node["marks"].array.contains(where: { $0.type == "textColor" }) {
          a[.foregroundColor] = NativeTheme.color("syntax-link")
        }
        a[.underlineStyle] = NSUnderlineStyle.single.rawValue
        a[.underlineColor] = NativeTheme.color("syntax-link").withAlphaComponent(0.34)
      default: break
      }
    }
    return a
  }
  static func color(_ hex: String) -> NSColor? {
    guard hex.hasPrefix("#"), hex.count == 7, let v = Int(hex.dropFirst(), radix: 16) else {
      return nil
    }
    return NSColor(
      srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
      blue: CGFloat(v & 255) / 255, alpha: 1)
  }
  static func decode(_ block: JSONValue, fontOverride: NSFont? = nil, baseColor: NSColor? = nil) -> NSAttributedString {
    let baseFont = fontOverride ?? font(for: block)
    let result = NSMutableAttributedString(string: "")
    for node in block.children {
      if node.type == "text" {
        result.append(
          NSAttributedString(
            string: node["text"].string, attributes: attributes(node, font: baseFont, baseColor: baseColor)))
      } else if node.type == "hardBreak" {
        result.append(
          NSAttributedString(string: "\n", attributes: attributes(node, font: baseFont, baseColor: baseColor)))
      } else {
        let label =
          node.type == "kangarooInlineMath" ? node["attrs"]["latex"].string : "〔\(node.type)〕"
        let size = (label as NSString).size(withAttributes: [
          .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        ])
        let image = NSImage(
          size: NSSize(width: max(24, size.width + 12), height: 24), flipped: false
        ) { rect in
          NSColor.controlBackgroundColor.setFill()
          NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
          (label as NSString).draw(
            at: NSPoint(x: 6, y: 4),
            withAttributes: [
              .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular),
              .foregroundColor: NativeTheme.color("editor-text"),
            ])
          return true
        }
        let math =
          node.type == "kangarooInlineMath"
          ? MathRendering.render(
            node["attrs"]["latex"].string, size: baseFont.pointSize, block: false) : nil
        let attachment = NSTextAttachment()
        attachment.image = math?.image ?? image
        attachment.bounds = NSRect(
          x: 0, y: -(math?.descent ?? 0), width: attachment.image!.size.width,
          height: attachment.image!.size.height)
        let text = NSMutableAttributedString(
          attributedString: NSAttributedString(attachment: attachment))
        text.addAttribute(
          .sourceNode, value: (try? node.encoded()) ?? Data(),
          range: NSRange(location: 0, length: text.length))
        result.append(text)
      }
    }
    return result
  }
  static func encode(_ text: NSAttributedString, blockType: String = "paragraph") -> [JSONValue] {
    var nodes: [JSONValue] = []
    text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attrs, range, _ in
      let original = (attrs[.sourceNode] as? Data).flatMap {
        try? JSONDecoder().decode(JSONValue.self, from: $0)
      }
      if attrs[.attachment] != nil, let original {
        nodes.append(original)
        return
      }
      let string = (text.string as NSString).substring(with: range)
      let lines = blockType == "codeBlock" ? [string] : string.components(separatedBy: "\n")
      for (i, line) in lines.enumerated() {
        if i > 0 {
          nodes.append(
            original?.type == "hardBreak" ? original! : .object(["type": .string("hardBreak")]))
        }
        if !line.isEmpty {
          var node = original?.type == "text" ? original! : JSONValue.text("")
          node["text"] = .string(line)
          // Merge adjacent equivalent runs without dropping unknown metadata.
          if var previous = nodes.last, previous.type == "text" {
            var x = previous
            var y = node
            x["text"] = .string("")
            y["text"] = .string("")
            if x == y {
              previous["text"] = .string(previous["text"].string + line)
              nodes[nodes.count - 1] = previous
              continue
            }
          }
          nodes.append(node)
        }
      }
    }
    return nodes
  }
}

final class BlockTextView: NSTextView, NSLayoutManagerDelegate, NSTextStorageDelegate {
  weak var listMarkerLane: ListMarkerLane?
  var inlineTaskPath: [Int]?
  var onInlineDate: ((Int?) -> Void)?
  var inlineDateButton: InlineTaskDateBadge?
  private(set) var insertingDateTrigger = false
  var linkSelectionRange: NSRange? { didSet { needsDisplay = true } }
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    headingStyle?.drawLabel()
    guard let range = linkSelectionRange, range.length > 0, NSMaxRange(range) <= (string as NSString).length,
      let layout = layoutManager, let container = textContainer else { return }
    let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
    NativeTheme.color("accent").withAlphaComponent(0.65).setStroke()
    layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, line, _ in
      let selected = NSIntersectionRange(glyphs, line)
      guard selected.length > 0 else { return }
      var rect = layout.boundingRect(forGlyphRange: selected, in: container)
      rect.origin.x += self.textContainerOrigin.x; rect.origin.y += self.textContainerOrigin.y
      let outline = NSBezierPath(roundedRect: rect.insetBy(dx: -2, dy: -1), xRadius: 3, yRadius: 3)
      outline.lineWidth = 1.5; outline.stroke()
    }
  }
  var selectionAnchorOffset = 0
  override func setSelectedRanges(
    _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool
  ) {
    if let range = ranges.first?.rangeValue {
      if let outline = linkSelectionRange, outline != range { linkSelectionRange = nil }
      let old = selectedRange()
      if range.length == 0 {
        selectionAnchorOffset = range.location
      } else if old.length == 0
        && (old.location == range.location || old.location == NSMaxRange(range))
      {
        selectionAnchorOffset = old.location
      } else if selectionAnchorOffset != range.location
        && selectionAnchorOffset != NSMaxRange(range)
      {
        selectionAnchorOffset =
          NSMaxRange(old) == NSMaxRange(range) ? NSMaxRange(range) : range.location
      }
    }
    super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
  }
  var onPrepareTyping: ((BlockTextView) -> Void)?
  var onBeginComposition: ((BlockTextView) -> BlockTextView?)?
  var onEndComposition: ((BlockTextView) -> Void)?
  var onCancelComposition: (() -> Bool)?
  override func cancelOperation(_ sender: Any?) {
    if onCancelComposition?() != true { super.cancelOperation(sender) }
  }
  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    if !hasMarkedText() {
      let target = onBeginComposition?(self)
      if hasDocumentSelection?() == true { return }
      if let target, target !== self {
        target.setMarkedText(
          string, selectedRange: selectedRange,
          replacementRange: NSRange(location: NSNotFound, length: 0))
        return
      }
    }
    if !hasMarkedText() { onPrepareTyping?(self) }
    super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
  }
  override func unmarkText() {
    super.unmarkText()
    onEndComposition?(self)
  }
  override func resignFirstResponder() -> Bool {
    if hasMarkedText() { unmarkText() }
    return super.resignFirstResponder()
  }
  var onDoubleClick: ((BlockTextView, NSEvent) -> Bool)?
  var onLinkMenu: ((BlockTextView, NSEvent) -> NSMenu?)?
  var onPointer: ((BlockTextView, NSEvent, Bool) -> Bool)?
  var onPointerEnd: (() -> Void)?
  var onSelectAll: (() -> Void)?
  var onCopy: ((Bool) -> Bool)?
  var onPaste: (() -> Bool)?
  weak var assetDropTarget: AssetDropScrollView?
  var onReplaceSelection: ((String) -> Bool)?
  var onMarkdownShortcut: ((BlockTextView, String) -> Bool)?
  var onUndoMarkdownInput: ((BlockTextView) -> Bool)?
  var onSoftBreak: (() -> Bool)?
  var hasDocumentSelection: (() -> Bool)?
  var onMathArrow: ((BlockTextView, Bool) -> Bool)?
  var onMoveUnit: ((BlockTextView, Bool, Bool, Bool) -> Bool)?
  var onMoveBoundary: ((BlockTextView, Bool, Bool) -> Bool)?
  var onMoveVertical: ((BlockTextView, Bool, Bool) -> Bool)?
  var onDocumentNavigation: ((DocumentNavigation) -> Bool)?
  override func moveToBeginningOfDocument(_ sender: Any?) {
    if hasMarkedText() || onDocumentNavigation?(.boundary(forward: false, extending: false)) != true {
      super.moveToBeginningOfDocument(sender)
    }
  }
  override func moveToEndOfDocument(_ sender: Any?) {
    if hasMarkedText() || onDocumentNavigation?(.boundary(forward: true, extending: false)) != true {
      super.moveToEndOfDocument(sender)
    }
  }
  override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) {
    if hasMarkedText() || onDocumentNavigation?(.boundary(forward: false, extending: true)) != true {
      super.moveToBeginningOfDocumentAndModifySelection(sender)
    }
  }
  override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) {
    if hasMarkedText() || onDocumentNavigation?(.boundary(forward: true, extending: true)) != true {
      super.moveToEndOfDocumentAndModifySelection(sender)
    }
  }
  override func pageUp(_ sender: Any?) {
    if hasMarkedText() || onDocumentNavigation?(.page(forward: false, extending: false)) != true {
      super.pageUp(sender)
    }
  }
  override func pageDown(_ sender: Any?) {
    if hasMarkedText() || onDocumentNavigation?(.page(forward: true, extending: false)) != true {
      super.pageDown(sender)
    }
  }
  override func pageUpAndModifySelection(_ sender: Any?) {
    if hasMarkedText() || onDocumentNavigation?(.page(forward: false, extending: true)) != true {
      super.pageUpAndModifySelection(sender)
    }
  }
  override func pageDownAndModifySelection(_ sender: Any?) {
    if hasMarkedText() || onDocumentNavigation?(.page(forward: true, extending: true)) != true {
      super.pageDownAndModifySelection(sender)
    }
  }
  override func scrollPageUp(_ sender: Any?) {
    if hasMarkedText() || onDocumentNavigation?(.scrollPage(forward: false)) != true {
      super.scrollPageUp(sender)
    }
  }
  override func scrollPageDown(_ sender: Any?) {
    if hasMarkedText() || onDocumentNavigation?(.scrollPage(forward: true)) != true {
      super.scrollPageDown(sender)
    }
  }
  override func scrollToBeginningOfDocument(_ sender: Any?) {
    if hasMarkedText() || onDocumentNavigation?(.scrollBoundary(forward: false)) != true {
      super.scrollToBeginningOfDocument(sender)
    }
  }
  override func scrollToEndOfDocument(_ sender: Any?) {
    if hasMarkedText() || onDocumentNavigation?(.scrollBoundary(forward: true)) != true {
      super.scrollToEndOfDocument(sender)
    }
  }

  override func moveUp(_ sender: Any?) {
    if onMoveVertical?(self, false, false) != true { super.moveUp(sender) }
  }
  override func moveDown(_ sender: Any?) {
    if onMoveVertical?(self, true, false) != true { super.moveDown(sender) }
  }
  override func moveUpAndModifySelection(_ sender: Any?) {
    if onMoveVertical?(self, false, true) != true { super.moveUpAndModifySelection(sender) }
  }
  override func moveDownAndModifySelection(_ sender: Any?) {
    if onMoveVertical?(self, true, true) != true { super.moveDownAndModifySelection(sender) }
  }
  override func mouseDown(with event: NSEvent) {
    if onDoubleClick?(self, event) == true { return }
    guard (1...3).contains(event.clickCount), !event.modifierFlags.contains(.option),
      !event.modifierFlags.contains(.command), onPointer?(self, event, false) == true
    else {
      super.mouseDown(with: event)
      return
    }
    defer { onPointerEnd?() }
    guard let trackingWindow = window else { return }
    while let next = trackingWindow.nextLeftDragEvent() {
      guard next.type != .leftMouseUp, window === trackingWindow else { break }
      _ = onPointer?(self, next, true)
    }
  }
  override func selectAll(_ sender: Any?) {
    if let onSelectAll { onSelectAll() } else { super.selectAll(sender) }
  }
  // AppKit checks both the shortcut and the menu. TextKit alone only
  // recognizes representations it can paste without the document importer.
  override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(paste(_:)), onPaste != nil {
      return isEditable && NativeApp.canPasteDocument()
    }
    return super.validateUserInterfaceItem(item)
  }
  // The document owns drag selections, including a drag within one paragraph.
  // TextKit sees only the insertion point at the head of that range.
  override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(paste(_:)), onPaste != nil {
      return validateUserInterfaceItem(menuItem)
    }
    if hasDocumentSelection?() == true {
      if menuItem.action == #selector(copy(_:)) { return true }
      if menuItem.action == #selector(cut(_:)) { return isEditable }
    }
    return super.validateMenuItem(menuItem)
  }
  override func copy(_ sender: Any?) { if onCopy?(false) != true { super.copy(sender) } }
  override func cut(_ sender: Any?) { if onCopy?(true) != true { super.cut(sender) } }
  override func insertText(_ string: Any, replacementRange: NSRange) {
    let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
    if !hasMarkedText(), hasDocumentSelection?() == true, onReplaceSelection?(text) == true {
      return
    }
    if !hasMarkedText() {
      if replacementRange.location == NSNotFound, onMarkdownShortcut?(self, text) == true { return }
      onPrepareTyping?(self)
    }
    let before = selectedRange()
    insertingDateTrigger = isEditable && inlineTaskPath != nil && !hasMarkedText() && text == "@" && before.length == 0
      && before.location == textStorage?.length && (replacementRange.location == NSNotFound || replacementRange == before)
    defer { insertingDateTrigger = false }
    super.insertText(string, replacementRange: replacementRange)
    if insertingDateTrigger && textStorage?.length == before.location + 1 { onInlineDate?(before.location) }
  }
  override func moveLeft(_ sender: Any?) {
    if hasMarkedText() { super.moveLeft(sender); return }
    if onMathArrow?(self, false) == true { return }
    if hasDocumentSelection?() == true || selectedRange() == NSRange(location: 0, length: 0),
      onMoveBoundary?(self, false, false) == true
    {
      return
    }
    super.moveLeft(sender)
  }
  override func moveRight(_ sender: Any?) {
    if hasMarkedText() { super.moveRight(sender); return }
    if onMathArrow?(self, true) == true { return }
    if hasDocumentSelection?() == true
      || selectedRange() == NSRange(location: (string as NSString).length, length: 0),
      onMoveBoundary?(self, true, false) == true
    {
      return
    }
    super.moveRight(sender)
  }
  private func extendRestoredSelection(forward: Bool) -> Bool {
    let range = selectedRange()
    guard range.length > 0, hasDocumentSelection?() != true else { return false }
    let anchor = selectionAnchorOffset
    let head = anchor == range.location ? NSMaxRange(range) : range.location
    let atBoundary = forward ? head == (string as NSString).length : head == 0
    if atBoundary && onMoveBoundary?(self, forward, true) == true { return true }
    // NSTextView resets its private anchor when a saved range is assigned. Move from
    // the saved head with TextKit so bidi and composed-character movement stay native.
    setSelectedRange(NSRange(location: head, length: 0))
    if forward { super.moveRight(nil) } else { super.moveLeft(nil) }
    let end = selectedRange().location
    setSelectedRange(NSRange(location: min(end, anchor), length: abs(end - anchor)))
    selectionAnchorOffset = anchor
    return true
  }
  override func moveLeftAndModifySelection(_ sender: Any?) {
    if hasMarkedText() { super.moveLeftAndModifySelection(sender); return }
    if extendRestoredSelection(forward: false) { return }
    if hasDocumentSelection?() == true || selectedRange().location == 0 {
      if onMoveBoundary?(self, false, true) == true { return }
    }
    super.moveLeftAndModifySelection(sender)
  }
  override func moveRightAndModifySelection(_ sender: Any?) {
    if hasMarkedText() { super.moveRightAndModifySelection(sender); return }
    if extendRestoredSelection(forward: true) { return }
    if hasDocumentSelection?() == true || NSMaxRange(selectedRange()) == (string as NSString).length
    {
      if onMoveBoundary?(self, true, true) == true { return }
    }
    super.moveRightAndModifySelection(sender)
  }
  var nodePath: [Int] = []
  var baseFont: NSFont = .systemFont(ofSize: 16)
  var tableLineHeight: CGFloat?
  var headingStyle: EditorHeadingStyle?
  var editorLineHeight: CGFloat?
  func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
    lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
    in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
    guard let editorLineHeight, let storage = layoutManager.textStorage else { return false }
    let range = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
    var containsAttachment = false
    storage.enumerateAttribute(.attachment, in: range) { value, _, stop in
      if value != nil { containsAttachment = true; stop.pointee = true }
    }
    guard !containsAttachment else { return false }
    lineFragmentRect.pointee.size.height = editorLineHeight
    lineFragmentUsedRect.pointee.size.height = editorLineHeight
    // Center the primary font in its line box, including when a fallback font draws the glyphs.
    baselineOffset.pointee = baseFont.ascender + (editorLineHeight - baseFont.ascender + baseFont.descender) / 2 - 0.65
    return true
  }
  func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions,
    range editedRange: NSRange, changeInLength delta: Int) {
    guard editorLineHeight != nil, editedRange.length > 0 else { return }
    textStorage.fixFontAttribute(in: editedRange)
    // Match the editor's emoji advance without changing text or UTF-16 offsets.
    textStorage.enumerateAttributes(in: editedRange) { attributes, range, _ in
      guard let font = attributes[.font] as? NSFont, font.fontName == "AppleColorEmoji" else {
        if attributes[.baselineOffset] != nil { textStorage.removeAttribute(.baselineOffset, range: range) }
        if let headingStyle, (attributes[.kern] as? CGFloat) != headingStyle.tracking {
          textStorage.addAttribute(.kern, value: headingStyle.tracking, range: range)
        }
        return
      }
      guard let fitted = NSFont(name: font.fontName, size: headingStyle?.emojiSize ?? baseFont.pointSize * (12.25 / 16)) else { return }
      if fitted.pointSize != font.pointSize {
        textStorage.addAttribute(.font, value: fitted, range: range)
      }
      if let headingStyle {
        let advance = ("🙂" as NSString).size(withAttributes: [.font: fitted]).width
        let kern = headingStyle.tracking + (headingStyle.emojiAdvance - advance)
        textStorage.addAttribute(.kern, value: kern, range: range)
      }
      textStorage.addAttribute(.baselineOffset, value: baseFont.pointSize * 0.1, range: range)
    }
  }
  private func lineStyle(_ original: NSParagraphStyle?) -> NSParagraphStyle? {
    guard let lineHeight = tableLineHeight ?? editorLineHeight else { return original }
    let style = original?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
    style.minimumLineHeight = lineHeight
    if headingStyle != nil {
      style.firstLineHeadIndent = EditorHeadingStyle.textInset
      style.headIndent = EditorHeadingStyle.textInset
    }
    if let tableLineHeight { style.maximumLineHeight = tableLineHeight }
    return style
  }
  var cellBackground: NSColor?
  private var baseTextColor: NSColor? {
    let ink = NativeTheme.color(headingStyle == nil ? "editor-text" : "text")
    guard let background = cellBackground, NativeTheme.contrast(ink, on: background) < 4.5 else { return ink }
    return NativeTheme.contrastingInk(for: background)
  }
  func attributes(for node: JSONValue) -> [NSAttributedString.Key: Any] {
    var attributes = RichText.attributes(node, font: baseFont, baseColor: baseTextColor)
    if let headingStyle { attributes[.kern] = headingStyle.tracking }
    if let style = lineStyle(nil) { attributes[.paragraphStyle] = style }
    return attributes
  }
  override var typingAttributes: [NSAttributedString.Key: Any] {
    get { super.typingAttributes }
    set {
      var attributes = newValue
      if let style = lineStyle(attributes[.paragraphStyle] as? NSParagraphStyle) {
        attributes[.paragraphStyle] = style
      }
      super.typingAttributes = attributes
    }
  }
  func renderedText(_ block: JSONValue) -> NSAttributedString {
    let result = NSMutableAttributedString(attributedString: RichText.decode(block, fontOverride: baseFont, baseColor: baseTextColor))
    if let headingStyle { result.addAttribute(.kern, value: headingStyle.tracking, range: NSRange(location: 0, length: result.length)) }
    if let style = lineStyle(nil) {
      result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))
    }
    return result
  }
  var onFocus: ((BlockTextView) -> Void)?
  var onMenu: ((BlockTextView) -> NSMenu?)?
  override func menu(for event: NSEvent) -> NSMenu? {
    let link = onLinkMenu?(self, event)
    let menu: NSMenu
    if hasDocumentSelection?() == true {
      // Asking TextKit for a word menu can replace the document selection.
      menu = NSMenu()
      menu.addItem(withTitle: NativeLanguage.text("剪切"), action: #selector(cut(_:)), keyEquivalent: "x").target = self
      menu.addItem(withTitle: NativeLanguage.text("复制"), action: #selector(copy(_:)), keyEquivalent: "c").target = self
      (delegate as? NativeApp)?.installPasteItems(in: menu)
      menu.addItem(withTitle: NativeLanguage.text("全选"), action: #selector(selectAll(_:)), keyEquivalent: "a").target = self
      if let link { menu.addItem(.separator()); menu.addItem(withTitle: link.title, action: nil, keyEquivalent: "").submenu = link }
    } else {
      if let link { return link }
      if let app = delegate as? NativeApp, selectedRange().length == 0,
        app.linkOffset(self, event: event) == nil {
        // Asking TextKit for a word menu here could move the insertion point.
        if app.activeDocumentRange() == nil { window?.makeFirstResponder(self) }
        menu = app.editorBlankMenu()
      } else {
        window?.makeFirstResponder(self)
        menu = super.menu(for: event) ?? NSMenu()
        (delegate as? NativeApp)?.installPasteItems(in: menu)
      }
    }
    guard let table = onMenu?(self) else { return menu }
    menu.addItem(.separator())
    let item = NSMenuItem(title: NativeLanguage.text("表格"), action: nil, keyEquivalent: "")
    item.submenu = table
    menu.addItem(item)
    return menu
  }
  var onNewline: ((BlockTextView) -> Bool)?
  var onIndent: ((BlockTextView, Bool) -> Bool)?
  override func keyDown(with event: NSEvent) {
    if (123...126).contains(event.keyCode), !hasMarkedText(),
      event.modifierFlags.intersection([.command, .control, .option]) == .option,
      onMoveUnit?(self, event.keyCode == 124 || event.keyCode == 125,
        event.modifierFlags.contains(.shift), event.keyCode >= 125) == true { return }
    if event.keyCode == 48, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
      !hasMarkedText(), onIndent?(self, event.modifierFlags.contains(.shift)) == true { return }
    let range = selectedRange()
    let anchor = range.length == 0 ? range.location : selectionAnchorOffset
    super.keyDown(with: event)
    if event.modifierFlags.contains(.shift), [115, 116, 119, 121, 123, 124, 125, 126].contains(event.keyCode) {
      let extended = selectedRange()
      if anchor == extended.location || anchor == NSMaxRange(extended) { selectionAnchorOffset = anchor }
    }
  }
  override func insertTab(_ sender: Any?) {
    if !hasMarkedText(), onIndent?(self, false) == true { return }
    super.insertTab(sender)
  }
  override func insertBacktab(_ sender: Any?) {
    if !hasMarkedText(), onIndent?(self, true) == true { return }
    super.insertBacktab(sender)
  }
  var onBoundaryDelete: ((BlockTextView, Bool) -> Bool)?
  override func deleteBackward(_ sender: Any?) {
    if !hasMarkedText(), hasDocumentSelection?() == true, onReplaceSelection?("") == true { return }
    if !hasMarkedText(), onUndoMarkdownInput?(self) == true { return }
    if !hasMarkedText(), selectedRange() == NSRange(location: 0, length: 0),
      onBoundaryDelete?(self, true) == true
    {
      return
    }
    if !hasMarkedText(), selectedRange().length == 0,
      let deletion = backwardDeletionRange(at: selectedRange().location),
      (deletion.length > 1 || deletion != (string as NSString).rangeOfComposedCharacterSequence(at: selectedRange().location - 1)) {
      insertText("", replacementRange: deletion)
      return
    }
    super.deleteBackward(sender)
  }
  override func deleteForward(_ sender: Any?) {
    if !hasMarkedText(), hasDocumentSelection?() == true, onReplaceSelection?("") == true { return }
    if !hasMarkedText(),
      selectedRange() == NSRange(location: (string as NSString).length, length: 0),
      onBoundaryDelete?(self, false) == true
    {
      return
    }
    super.deleteForward(sender)
  }
  override func insertLineBreak(_ sender: Any?) {
    if hasDocumentSelection?() == true, onSoftBreak?() == true { return }
    super.insertLineBreak(sender)
  }
  override func insertNewline(_ sender: Any?) {
    if hasDocumentSelection?() == true, NSApp.currentEvent?.modifierFlags.contains(.shift) == true,
      onSoftBreak?() == true
    {
      return
    }
    if NSApp.currentEvent?.modifierFlags.contains(.shift) != true {
      if onMarkdownShortcut?(self, "\n") == true || onNewline?(self) == true { return }
    }
    super.insertNewline(sender)
  }
  override var intrinsicContentSize: NSSize {
    guard let layoutManager, let textContainer else {
      return NSSize(width: NSView.noIntrinsicMetric, height: 30)
    }
    layoutManager.ensureLayout(for: textContainer)
    let height = max(
      layoutManager.usedRect(for: textContainer).height,
      layoutManager.extraLineFragmentTextContainer === textContainer
        ? layoutManager.extraLineFragmentRect.maxY : 0)
    return NSSize(
      width: NSView.noIntrinsicMetric,
      height: max(tableLineHeight.map(ceil) ?? editorLineHeight ?? 30,
        (editorLineHeight == nil ? ceil(height) : height) + 2 * textContainerInset.height,
        inlineDateFrame().map { ceil($0.maxY + textContainerInset.height) } ?? 0))
  }
  private func inlineDateFrame() -> NSRect? {
    guard let button = inlineDateButton, let layoutManager, let textContainer else { return nil }
    layoutManager.ensureLayout(for: textContainer)
    let fragment: NSRect
    if layoutManager.extraLineFragmentTextContainer === textContainer {
      fragment = layoutManager.extraLineFragmentUsedRect
    } else if layoutManager.numberOfGlyphs > 0 {
      fragment = layoutManager.lineFragmentUsedRect(forGlyphAt: layoutManager.numberOfGlyphs - 1, effectiveRange: nil)
    } else { fragment = .zero }
    let origin = textContainerOrigin
    let available = max(1, bounds.width - origin.x - 6)
    let size = button.labelSize(maxWidth: available)
    let x = origin.x + fragment.maxX + 6
    if x + size.width > bounds.width {
      return .init(origin: .init(x: origin.x + 6, y: origin.y + fragment.maxY), size: size)
    }
    return .init(origin: .init(x: x, y: max(0, origin.y + fragment.midY - size.height/2)), size: size)
  }

  override func didChangeText() {
    super.didChangeText()
    if inlineDateButton != nil { needsLayout = true }
  }
  override func layout() {
    super.layout()
    if let frame = inlineDateFrame() { inlineDateButton?.frame = frame }
    listMarkerLane?.updateFirstLine()
    invalidateIntrinsicContentSize()
  }
  override func becomeFirstResponder() -> Bool {
    let ok = super.becomeFirstResponder()
    if ok { onFocus?(self) }
    return ok
  }
  override func paste(_ sender: Any?) { if onPaste?() != true { pasteAsPlainText(sender) } }
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    assetDropTarget?.draggingEntered(sender) ?? []
  }
  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    assetDropTarget?.draggingUpdated(sender) ?? []
  }
  override func draggingExited(_ sender: (any NSDraggingInfo)?) {
    assetDropTarget?.draggingExited(sender)
  }
  override func draggingEnded(_ sender: any NSDraggingInfo) {
    assetDropTarget?.draggingEnded(sender)
  }
  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    assetDropTarget?.prepareForDragOperation(sender) ?? false
  }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    assetDropTarget?.performDragOperation(sender) ?? false
  }
}
