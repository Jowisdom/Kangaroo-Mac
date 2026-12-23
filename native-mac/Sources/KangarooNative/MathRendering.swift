import AppKit
import KangarooCore
import SwiftMath

final class MathRenderResult: NSObject {
  let image: NSImage
  let descent: CGFloat
  let error: String?
  init(image: NSImage, descent: CGFloat, error: String?) {
    self.image = image
    self.descent = descent
    self.error = error
  }
}
enum MathRendering {
  static let cache: NSCache<NSString, MathRenderResult> = {
    let cache = NSCache<NSString, MathRenderResult>()
    cache.countLimit = 128
    return cache
  }()
  static func render(_ latex: String, size: CGFloat, block: Bool, color: NSColor? = nil) -> MathRenderResult {
    if !Thread.isMainThread {
      return DispatchQueue.main.sync { render(latex, size: size, block: block, color: color) }
    }
    let key = "\(size):\(block):\(color?.description ?? NativeTheme.current.id):\(latex)" as NSString
    if let found = cache.object(forKey: key) { return found }
    let label = MTMathUILabel()
    label.fontSize = size
    label.labelMode = block ? .display : .text
    label.contentInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
    label.textColor = color ?? NativeTheme.color("editor-text")
    label.latex = latex
    label.frame = NSRect(origin: .zero, size: label.fittingSize)
    label.layout()
    if label.error == nil, let display = label.displayList,
      display.width.isFinite, display.ascent.isFinite, display.descent.isFinite,
      display.width < 30_000, display.ascent + display.descent < 30_000
    {
      let image = NSImage(
        size: NSSize(
          width: max(8, ceil(display.width) + 8),
          height: max(size, ceil(display.ascent + display.descent) + 8)), flipped: false
      ) { _ in
        guard let context = NSGraphicsContext.current?.cgContext else { return false }
        context.saveGState()
        display.draw(context)
        context.restoreGState()
        return true
      }
      let result = MathRenderResult(image: image, descent: display.descent + 4, error: nil)
      cache.setObject(result, forKey: key)
      return result
    }
    let message = label.error?.localizedDescription ?? "此公式暂不能排版"
    let fallbackText = latex.isEmpty ? "空公式" : latex
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
      .foregroundColor: NSColor.secondaryLabelColor,
    ]
    let measured = (fallbackText as NSString).size(withAttributes: attributes)
    let image = NSImage(
      size: NSSize(
        width: min(2000, max(40, measured.width + 12)), height: max(28, measured.height + 8)),
      flipped: false
    ) { rect in
      NSColor.controlBackgroundColor.setFill()
      NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
      (fallbackText as NSString).draw(at: NSPoint(x: 6, y: 4), withAttributes: attributes)
      return true
    }
    let result = MathRenderResult(image: image, descent: 4, error: message)
    cache.setObject(result, forKey: key)
    return result
  }
}

final class MathSourceView: NSTextView {
  var handleKey: ((NSEvent) -> Bool)?
  override func keyDown(with event: NSEvent) {
    if !hasMarkedText(), handleKey?(event) == true { return }
    super.keyDown(with: event)
  }
}

/// Show full lines even when the user resizes the panel between line heights.
private final class MathSourceArea: NSView {
  let scroll = NSScrollView()
  override func mouseDown(with event: NSEvent) {
    // Give the padding the same click target as the text itself.
    guard let text = scroll.documentView as? NSTextView else { return }
    window?.makeFirstResponder(text)
    let point = text.convert(event.locationInWindow, from: nil)
    text.setSelectedRange(NSRange(location: text.characterIndexForInsertion(at: point), length: 0))
  }
  override func layout() {
    super.layout()
    guard let text = scroll.documentView as? NSTextView, let font = text.font,
      let layout = text.layoutManager else { return }
    let line = layout.defaultLineHeight(for: font)
    let rows = max(1, floor((bounds.height - 10) / line))
    let height = ceil(rows * line)
    let rect = NSRect(x: 0, y: floor((bounds.height - height) / 2), width: bounds.width, height: height)
    if scroll.frame != rect {
      scroll.frame = rect
      if window?.firstResponder === text { text.scrollRangeToVisible(text.selectedRange()) }
    }
  }
}

/// Keep the typeset size independent of the panel size. Equations that fit
/// are centered, while long rows and tall matrices can be scrolled.
private final class MathPreviewScroll: NSScrollView {
  var appearanceChanged: (() -> Void)?
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    appearanceChanged?()
  }

  override func layout() {
    super.layout()
    guard let canvas = documentView as? NSImageView else { return }
    let math = canvas.image?.size ?? .zero
    let size = NSSize(width: max(contentSize.width, math.width + 16),
                      height: max(contentSize.height, math.height + 8))
    if canvas.frame.size != size { canvas.setFrameSize(size) }
  }
}

final class MathEditorController: NSWindowController, NSTextViewDelegate, NSWindowDelegate {
  weak var documentSession: Session?
  let source = MathSourceView()
  let saveButton = NSButton()
  let deleteButton = NSButton()
  let delimiterPicker = NSPopUpButton(frame: .zero, pullsDown: false)
  let preview = NSImageView()
  let status = NSTextField(wrappingLabelWithString: "")
  private let previewScroll = MathPreviewScroll()
  let block: Bool
  var onSave: ((String, String) -> Bool)?
  var onDelete: (() -> Bool)?
  var onClose: (() -> Void)?

  init(latex: String, delimiter: String, block: Bool, editingExisting: Bool) {
    self.block = block
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 472, height: block ? 196 : 158),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    super.init(window: panel)
    panel.title = NativeLanguage.text(block ? "块级公式" : "行内公式")
    panel.titlebarAppearsTransparent = true
    panel.contentMinSize = NSSize(width: 344, height: block ? 164 : 144)
    panel.isReleasedWhenClosed = false
    panel.delegate = self
    let root = panel.contentView!

    let surface = NSBox()
    surface.boxType = .custom
    surface.titlePosition = .noTitle
    surface.contentViewMargins = .zero
    surface.cornerRadius = 9
    surface.borderWidth = 1
    surface.borderColor = .separatorColor
    surface.fillColor = .textBackgroundColor
    let content = surface.contentView!
    let input = MathSourceArea()
    let scroll = input.scroll
    input.addSubview(scroll)
    scroll.hasVerticalScroller = true
    scroll.documentView = source
    source.isRichText = false
    source.allowsUndo = true
    source.drawsBackground = false
    source.isAutomaticQuoteSubstitutionEnabled = false
    source.isAutomaticDashSubstitutionEnabled = false
    source.isAutomaticTextReplacementEnabled = false
    source.isContinuousSpellCheckingEnabled = false
    source.isAutomaticSpellingCorrectionEnabled = false
    source.textContainerInset = NSSize(width: 10, height: 0)
    source.textContainer?.lineFragmentPadding = 0
    source.setAccessibilityLabel(NativeLanguage.text("LaTeX 公式"))
    source.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
    source.isVerticallyResizable = true
    source.autoresizingMask = [.width]
    source.textContainer?.widthTracksTextView = true
    source.string = latex
    source.delegate = self
    panel.initialFirstResponder = source

    let divider = NSBox()
    divider.boxType = .separator
    preview.imageScaling = .scaleNone
    preview.imageAlignment = .alignCenter
    previewScroll.documentView = preview
    previewScroll.hasVerticalScroller = true
    previewScroll.hasHorizontalScroller = true
    previewScroll.setAccessibilityLabel(NativeLanguage.current == "en" ? "Equation preview" : "公式预览")
    for area in [scroll, previewScroll] {
      area.borderType = .noBorder
      area.drawsBackground = false
      area.autohidesScrollers = true
      area.scrollerStyle = .overlay
    }
    status.font = .systemFont(ofSize: 12)
    status.alignment = .center
    status.maximumNumberOfLines = 2
    status.lineBreakMode = .byTruncatingTail
    for view in [input, divider, previewScroll, status] {
      view.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(view)
    }
    let actions = makeActions(delimiter: delimiter, editingExisting: editingExisting)
    for view in [surface, actions] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }
    NSLayoutConstraint.activate([
      surface.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
      surface.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
      surface.topAnchor.constraint(equalTo: root.topAnchor, constant: 5),
      surface.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -47),
      input.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 2),
      input.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -2),
      input.topAnchor.constraint(equalTo: content.topAnchor, constant: 2),
      input.heightAnchor.constraint(equalTo: content.heightAnchor, multiplier: block ? 0.43 : 0.36),
      divider.topAnchor.constraint(equalTo: input.bottomAnchor),
      divider.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
      divider.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
      previewScroll.topAnchor.constraint(equalTo: divider.bottomAnchor),
      previewScroll.leadingAnchor.constraint(equalTo: input.leadingAnchor),
      previewScroll.trailingAnchor.constraint(equalTo: input.trailingAnchor),
      previewScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -2),
      status.centerYAnchor.constraint(equalTo: previewScroll.centerYAnchor),
      status.leadingAnchor.constraint(equalTo: divider.leadingAnchor),
      status.trailingAnchor.constraint(equalTo: divider.trailingAnchor),
      actions.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
      actions.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
      actions.centerYAnchor.constraint(equalTo: surface.bottomAnchor, constant: 23),
    ])
    previewScroll.appearanceChanged = { [weak self] in self?.updatePreview() }
    updatePreview()
  }

  private func makeActions(delimiter: String, editingExisting: Bool) -> NSStackView {
    delimiterPicker.addItems(withTitles: block ? [#"\[ … \]"#, "$$ … $$"] : [#"\( … \)"#, "$ … $"])
    delimiterPicker.selectItem(at: delimiter == "dollar" ? 1 : 0)
    delimiterPicker.controlSize = .small
    delimiterPicker.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    delimiterPicker.toolTip = NativeLanguage.text("Markdown 定界符")
    delimiterPicker.setAccessibilityLabel(delimiterPicker.toolTip)

    let remove = NativeLanguage.text("删除公式")
    deleteButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: remove)
    deleteButton.imagePosition = .imageOnly
    deleteButton.isBordered = false
    deleteButton.contentTintColor = .secondaryLabelColor
    deleteButton.setAccessibilityLabel(remove)
    deleteButton.toolTip = remove
    deleteButton.target = self
    deleteButton.action = #selector(removeFormula)
    deleteButton.isHidden = !editingExisting

    let cancel = NSButton(title: NativeLanguage.text("取消"), target: self, action: #selector(cancel))
    cancel.keyEquivalent = "\u{1b}"
    saveButton.title = NativeLanguage.text("保存") + (block ? "  ⌘↩" : "  ↩")
    saveButton.setAccessibilityLabel(NativeLanguage.text("保存"))
    saveButton.toolTip = NativeLanguage.text(block ? "⌘/Ctrl + Enter 保存" : "Enter 保存")
    saveButton.target = self
    saveButton.action = #selector(save)
    saveButton.bezelStyle = .rounded
    saveButton.keyEquivalent = "\r"
    saveButton.keyEquivalentModifierMask = [.command]
    source.handleKey = { [weak self] event in
      guard let self else { return false }
      if event.keyCode == 53 { self.cancel(); return true }
      if [36, 76].contains(event.keyCode),
        !self.block || !event.modifierFlags.intersection([.command, .control]).isEmpty {
        self.save()
        return true
      }
      return false
    }

    let actions = NSStackView(views: [delimiterPicker, deleteButton, NSView(), cancel, saveButton])
    actions.orientation = .horizontal
    actions.alignment = .centerY
    actions.spacing = 8
    NSLayoutConstraint.activate([
      deleteButton.widthAnchor.constraint(equalToConstant: 26),
      deleteButton.heightAnchor.constraint(equalToConstant: 26),
      cancel.widthAnchor.constraint(greaterThanOrEqualToConstant: 62),
      saveButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 78),
    ])
    return actions
  }

  required init?(coder: NSCoder) { fatalError() }
  func textDidChange(_ notification: Notification) { updatePreview() }
  func updatePreview() {
    let latex = source.string
    let empty = latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let multiline = !block && latex.contains(where: { $0.isNewline })
    saveButton.isEnabled = !empty && !multiline
    // SwiftMath captures CGColors as it lays out glyphs. Resolve the panel's
    // appearance now so cached glyphs and fraction bars use the same ink.
    var ink: NSColor?
    previewScroll.effectiveAppearance.performAsCurrentDrawingAppearance {
      ink = NSColor(cgColor: NSColor.labelColor.cgColor)
    }
    let result = saveButton.isEnabled
      ? MathRendering.render(latex, size: block ? 22 : 20, block: block, color: ink) : nil
    let english = NativeLanguage.current == "en"
    if empty {
      status.stringValue = english ? "Type LaTeX to preview" : "输入 LaTeX 即可预览"
    } else if multiline {
      status.stringValue = NativeLanguage.text("行内公式不能换行")
    } else if result?.error != nil {
      status.stringValue = english ? "Preview unavailable. You can still save the LaTeX." : "暂时无法预览，仍可保存源码"
    } else {
      status.stringValue = ""
    }
    status.toolTip = result?.error
    status.textColor = empty ? .secondaryLabelColor : .systemOrange
    status.isHidden = status.stringValue.isEmpty
    preview.image = status.isHidden ? result?.image : nil
    preview.setAccessibilityLabel(status.isHidden ? latex : "")
    previewScroll.needsLayout = true
  }
  @objc func save() {
    updatePreview()
    guard saveButton.isEnabled else { return }
    if onSave?(source.string, delimiterPicker.indexOfSelectedItem == 1 ? "dollar" : "bracket") == true { close() }
  }
  @objc func removeFormula() {
    if onDelete?() == true { close() }
  }
  @objc func cancel() { close() }
  func windowWillClose(_ notification: Notification) { onClose?() }
}

extension NativeApp {
  // v3 compares String(raw || "bracket") before creating an edit transaction.
  private func savedMathDelimiter(_ raw: JSONValue) -> String? {
    switch raw {
    case .null, .bool(false), .number(0), .string(""): return "bracket"
    case .string(let value): return value
    case .array(var values):
      while values.count == 1 {
        if case .string(let value) = values[0] { return value }
        guard case .array(let nested) = values[0] else { return nil }
        values = nested
      }
      return nil
    default: return nil
    }
  }
  @objc func insertInlineMath() { openMathEditor(path: nil, block: false) }
  @objc func insertBlockMath() { openMathEditor(path: nil, block: true) }
  func openMathEditor(path: [Int]?, block: Bool) {
    focused?.unmarkText()
    guard let session = current, session.store.warning == nil else { return }
    let original = session.document
    if let path, let index = path.last {
      let node = original.node(at: path)
      guard node.type == (block ? "kangarooBlockMath" : "kangarooInlineMath") else { return }
      if block { selectMedia(path) }
      else {
        let parent = Array(path.dropLast())
        let offset = original.node(at: parent).children.prefix(index).reduce(0) { $0 + DocumentModel.nodeSize($1) }
        restoreSelection(EditorSelection(path: parent, range: .init(location: offset, length: 1), inlineMathNode: true))
      }
    }
    let range = activeDocumentRange()
    let before = selection()
    let attrs = path.map { original.node(at: $0)["attrs"] }
    let controller = MathEditorController(latex: attrs?["latex"].string ?? "",
      delimiter: attrs?["delimiter"].string ?? "bracket", block: block, editingExisting: path != nil)
    controller.documentSession = session
    mathEditor?.close()
    mathEditor = controller
    controller.onClose = { [weak self, weak controller] in
      if self?.mathEditor === controller { self?.mathEditor = nil }
    }
    controller.onSave = { [weak self] latex, delimiter in
      guard let self else { return false }
      guard self.current === session, session.document == original else {
        self.show(BundleFailure("文档已经改变，请保留此处的公式源码并重新选择插入位置。"))
        return false
      }
      do {
        try self.commitMath(
          latex, delimiter: delimiter, path: path, block: block, range: range, session: session, before: before)
        return true
      } catch {
        self.show(error)
        return false
      }
    }
    if let path {
      controller.onDelete = { [weak self] in
        guard let self, self.current === session, session.store.warning == nil, session.document == original else { return false }
        let node = original.node(at: path)
        guard node.type == (block ? "kangarooBlockMath" : "kangarooInlineMath") else { return false }
        do {
          let position = try DocumentModel.position(in: original, path: path, offset: 0) - 1
          let parent = original.node(at: Array(path.dropLast()))
          let needsParagraph = ["tableCell", "tableHeader"].contains(parent.type) && parent.children.count == 1
          let edit = try DocumentModel.replaceFitted(original, from: position, to: position + DocumentModel.nodeSize(node),
            with: DocumentSlice(content: needsParagraph ? [.paragraph()] : []))
          self.change(edit.document, session: session, rerender: true, undoSelection: before)
          self.selectNearDocumentPosition(min(position, DocumentModel.contentSize(session.document)), forward: false)
          return true
        } catch { self.show(error); return false }
      }
    }
    controller.window?.center()
    controller.showWindow(nil)
    controller.window?.makeFirstResponder(controller.source)
    if path != nil { controller.source.selectAll(nil) }
  }
  func commitMath(
    _ latex: String, delimiter: String, path: [Int]?, block: Bool, range: DocumentSelection?, session: Session,
    before: EditorSelection?
  ) throws {
    guard session.store.warning == nil else { return }
    var document = session.document
    var caret: Int?
    var target: EditorSelection?
    if let path {
      var node = document.node(at: path)
      guard ["kangarooInlineMath", "kangarooBlockMath"].contains(node.type) else { return }
      if node["attrs"]["latex"].string == latex && savedMathDelimiter(node["attrs"]["delimiter"]) == delimiter { return }
      node["attrs"]["delimiter"] = .string(delimiter)
      node["attrs"]["latex"] = .string(latex)
      document.replace(at: path, with: node)
      if block {
        target = EditorSelection(path: path, range: .init(location: 0, length: 0), mediaPath: path)
      } else if let index = path.last {
        let parent = Array(path.dropLast())
        let offset = document.node(at: parent).children.prefix(index).reduce(0) { $0 + DocumentModel.nodeSize($1) }
        target = EditorSelection(path: parent, range: .init(location: offset, length: 1), inlineMathNode: true)
      }
    } else {
      let node: JSONValue = .object([
        "type": .string(block ? "kangarooBlockMath" : "kangarooInlineMath"),
        "attrs": .object(["latex": .string(latex), "delimiter": .string(delimiter)]),
      ])
      let selected =
        range
        ?? DocumentSelection(
          anchor: DocumentModel.contentSize(document), head: DocumentModel.contentSize(document))
      if block, selected.from == selected.to, let empty = DocumentModel.textBlocks(in: document).first(where: {
        $0.start == selected.from && $0.length == 0 && $0.node.type == "paragraph"
      }) {
        document = try DocumentModel.replaceFitted(document, from: empty.start - 1, to: empty.start + 1,
          with: DocumentSlice(content: [node])).document
        if document.node(at: empty.path).type == node.type {
          target = EditorSelection(path: empty.path, range: .init(location: 0, length: 0), mediaPath: empty.path)
        } else {
          target = EditorSelection(path: empty.path, range: .init(location: 0, length: 0),
            documentRange: DocumentSelection(anchor: empty.start - 1, head: empty.start + 1))
        }
      } else {
        let edit = try DocumentModel.replaceFitted(document, from: selected.from, to: selected.to,
          with: DocumentSlice(content: block ? [node, .paragraph()] : [node]))
        document = edit.document
        if !block, let entry = DocumentModel.textBlocks(in: document).first(where: {
          $0.start <= edit.caret - 1 && edit.caret <= $0.start + $0.length
        }) {
          target = EditorSelection(path: entry.path, range: .init(location: edit.caret - entry.start - 1, length: 1), inlineMathNode: true)
        } else { caret = edit.caret }
      }
    }
    change(document, session: session, rerender: true, afterSelection: target, undoSelection: before)
    if let caret, let point = point(for: caret) { restoreSelection(point) }
  }
  func handleMathDoubleClick(_ text: BlockTextView, event: NSEvent) -> Bool {
    guard event.clickCount == 2, !text.hasMarkedText(), let session = current,
      textViews.contains(where: { $0 === text }), let charIndex = linkOffset(text, event: event)
    else { return false }
    var offset = 0
    for (index, node) in session.document.node(at: text.nodePath).children.enumerated() {
      if offset == charIndex && node.type == "kangarooInlineMath" {
        openMathEditor(path: text.nodePath + [index], block: false)
        return true
      }
      offset += DocumentModel.nodeSize(node)
    }
    return false
  }
  func textView(
    _ textView: NSTextView, doubleClickedOn cell: NSTextAttachmentCellProtocol,
    in cellFrame: NSRect, at charIndex: Int
  ) {
    guard let text = textView as? BlockTextView, let session = current else { return }
    var offset = 0
    for (index, node) in session.document.node(at: text.nodePath).children.enumerated() {
      if offset == charIndex, node.type == "kangarooInlineMath" {
        openMathEditor(path: text.nodePath + [index], block: false)
        return
      }
      offset += DocumentModel.nodeSize(node)
    }
  }
}
