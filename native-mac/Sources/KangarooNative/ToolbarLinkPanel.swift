import AppKit
import KangarooCore

extension NativeApp {
  @objc func showToolbarLink(_ sender: Any?) {
    guard let trigger = formatButtons["link"], trigger.isEnabled, let session = current,
      session.store.warning == nil else { return }
    trigger.state = .off
    if let panel = formatPopover as? ToolbarLinkPanel, panel.isShown { panel.cancel(); return }
    formatPopover?.close()
    focused?.unmarkText()
    guard let range = selectedHeadCellContent() ?? activeDocumentRange(),
      let slice = try? DocumentModel.slice(session.document, from: range.from, to: range.to) else { return }
    // ProseMirror textBetween uses a separator between text blocks and skips inline atoms.
    func strings(_ nodes: [JSONValue]) -> [String] {
      if nodes.allSatisfy(DocumentModel.isInline) {
        return [nodes.filter { $0.type == "text" }.map { $0["text"].string }.joined()]
      }
      return nodes.flatMap { DocumentModel.isTextBlock($0) ? strings($0.children) :
        ($0.children.isEmpty ? [] : strings($0.children)) }
    }
    let panel = ToolbarLinkPanel(owner: self, session: session, trigger: trigger, range: range,
      label: strings(slice.content).joined(separator: " "))
    formatPopover = panel
    panel.show()
    trigger.trackPanel(panel)
  }
}

final class ToolbarLinkField: NSTextField {
  var onFocus: (() -> Void)?
  override func mouseDown(with event: NSEvent) {
    super.mouseDown(with: event)
    if currentEditor() != nil { onFocus?() }
  }
  override func becomeFirstResponder() -> Bool {
    let accepted = super.becomeFirstResponder()
    if accepted { onFocus?() }
    return accepted
  }
}

final class ToolbarLinkFieldCell: NSTextFieldCell {
  var horizontalPadding: CGFloat = 7
  private var positioningEditor = false
  override func drawingRect(forBounds rect: NSRect) -> NSRect {
    if positioningEditor { return rect }
    let inset = rect.insetBy(dx: horizontalPadding, dy: 0)
    let typeface = font ?? .systemFont(ofSize: 12)
    let height = min(inset.height, ceil(typeface.ascender - typeface.descender + typeface.leading) + 1)
    return NSRect(x: inset.minX, y: inset.midY - height / 2, width: inset.width, height: height)
  }
  override func select(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?,
    start selStart: Int, length selLength: Int) {
    let rect = drawingRect(forBounds: frame)
    positioningEditor = true
    defer { positioningEditor = false }
    super.select(withFrame: rect, in: view, editor: editor, delegate: delegate, start: selStart, length: selLength)
  }
  override func edit(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
    let rect = drawingRect(forBounds: frame)
    positioningEditor = true
    defer { positioningEditor = false }
    super.edit(withFrame: rect, in: view, editor: editor, delegate: delegate, event: event)
  }

}

final class ToolbarLinkSubmit: PopoverActionButton {
  override func draw(_ dirtyRect: NSRect) {
    let accent = NativeTheme.color("accent")
    accent.withAlphaComponent(0.16).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    if window?.firstResponder === self {
      accent.setStroke()
      let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
      ring.lineWidth = 2
      ring.stroke()
    }
    let text = NSAttributedString(string: title, attributes: [.font: font ?? .systemFont(ofSize: 12), .foregroundColor: accent])
    text.draw(at: NSPoint(x: (bounds.width - text.size().width) / 2, y: (bounds.height - text.size().height) / 2))
  }
}

final class ToolbarLinkPanel: NSObject, FormatPanelPresentation, NSTextFieldDelegate {
  private weak var owner: NativeApp?
  private weak var trigger: FormatToolButton?
  private weak var session: Session?
  private let document: JSONValue
  private let before: EditorSelection?
  private let range: DocumentSelection
  private let keyboardOpened: Bool
  private var monitor: Any?
  private let controller = NSViewController()
  let label = ToolbarLinkField()
  let href = ToolbarLinkField()
  let submit = ToolbarLinkSubmit("插入链接") {}
  var isShown: Bool { controller.isViewLoaded && controller.view.superview != nil }
  var contentViewController: NSViewController? { controller }
  var contentSize: NSSize {
    get { controller.view.frame.size }
    set { controller.view.setFrameSize(newValue) }
  }

  init(owner: NativeApp, session: Session, trigger: FormatToolButton, range: DocumentSelection, label value: String) {
    self.owner = owner
    self.trigger = trigger
    self.session = session
    document = session.document
    before = owner.selection()
    self.range = range
    keyboardOpened = openedToolbarPanelWithKeyboard(trigger)
    super.init()
    controller.view = toolbarPanelSurface()
    controller.view.setAccessibilityLabel(NativeLanguage.text("插入链接"))
    controller.view.setAccessibilityRole(.group)
    func caption(_ value: String, y: CGFloat, title: Bool = false) {
      let text = NSTextField(labelWithString: value)
      text.textColor = NativeTheme.color("text")
      text.font = .systemFont(ofSize: title ? 12 : 14, weight: title ? .semibold : .regular)
      text.frame = NSRect(x: title ? 17 : 11, y: y, width: 216, height: 21)
      controller.view.addSubview(text)
    }
    caption("插入链接", y: 15, title: true)
    caption("显示文字", y: 43.5)
    caption("链接地址", y: 108)
    label.stringValue = value
    let lower = value.lowercased()
    href.stringValue = ["https://","http://","mailto:"].contains(where: lower.hasPrefix) ? value : ""
    href.placeholderString = "https://"
    for (field, name, y) in [(label, "显示文字", 68.0), (href, "链接地址", 132.5)] {
      let value = field.stringValue, placeholder = field.placeholderString
      field.cell = ToolbarLinkFieldCell(textCell: value)
      field.isEditable = true
      field.isSelectable = true
      field.usesSingleLineMode = true
      field.isBordered = false
      field.drawsBackground = false
      field.placeholderString = placeholder
      field.wantsLayer = true
      field.layer?.cornerRadius = 6
      field.layer?.backgroundColor = NativeTheme.color("menu-bg").cgColor
      field.focusRingType = .none
      field.font = .systemFont(ofSize: 12)
      field.textColor = NativeTheme.color("text")
      field.frame = NSRect(x: 11, y: y, width: 222, height: 32)
      field.delegate = self
      field.onFocus = { [weak self, weak field] in self?.updateFieldBorders(active: field) }
      field.setAccessibilityLabel(name)
      controller.view.addSubview(field)
    }
    updateFieldBorders()
    submit.frame = NSRect(x: 11, y: 174.5, width: 222, height: 32)
    submit.onPress = { [weak self] in self?.save() }
    submit.font = .systemFont(ofSize: 12)
    controller.view.addSubview(submit)
  }

  func controlTextDidBeginEditing(_ notification: Notification) { updateFieldBorders() }
  func controlTextDidEndEditing(_ notification: Notification) { updateFieldBorders() }
  private func updateFieldBorders(active: NSTextField? = nil) {
    for field in [label, href] {
      let focused = active.map { $0 === field } ?? (field.currentEditor() != nil)
      field.layer?.borderWidth = focused ? 2 : 1
      field.layer?.borderColor = NativeTheme.color(focused ? "accent" : "button-border").cgColor
    }
  }
  func show() {
    guard let owner, let trigger, let host = owner.window.contentView else { return }
    host.addSubview(controller.view, positioned: .above, relativeTo: nil)
    position()
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(position), name: NSWindow.didResizeNotification, object: owner.window)
    if let clip = trigger.enclosingScrollView?.contentView {
      clip.postsBoundsChangedNotifications = true
      center.addObserver(self, selector: #selector(position), name: NSView.boundsDidChangeNotification, object: clip)
    }
    center.addObserver(self, selector: #selector(close), name: NSWindow.didResignKeyNotification, object: owner.window)
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .keyDown]) { [weak self] in
      self?.handle($0) == true ? nil : $0
    }
    owner.window.makeFirstResponder(label)
    updateFieldBorders()
    label.currentEditor()?.selectedRange = NSRange(location: label.stringValue.utf16.count, length: 0)
  }
  @objc private func position() {
    guard let trigger, let host = controller.view.superview else { return }
    let anchor = host.convert(trigger.bounds, from: trigger)
    let width: CGFloat = 244, height: CGFloat = 217.5
    let x = max(8, min(anchor.minX - width - 8, host.bounds.width - width - 8))
    let top = host.isFlipped ? anchor.minY : anchor.maxY - height
    controller.view.frame = NSRect(x: x, y: max(8, min(top, host.bounds.height - height - 8)), width: width, height: height)
  }
  func refreshValidity() {
    if isShown && (owner?.current !== session || session?.document != document) { close() }
  }
  func cancel() {
    close()
    if keyboardOpened { owner?.window.makeFirstResponder(trigger) }
    else if owner?.current === session && session?.document == document { owner?.restoreSelection(before) }
  }
  @objc func close() {
    guard isShown else { return }
    if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    NotificationCenter.default.removeObserver(self)
    controller.view.removeFromSuperview()
    NotificationCenter.default.post(name: NSPopover.didCloseNotification, object: self)
  }
  func handle(_ event: NSEvent) -> Bool {
    guard let owner, let trigger, event.window === owner.window else { close(); return false }
    if event.type != .keyDown {
      if event.type == .leftMouseDown || event.type == .leftMouseUp,
        let field = [label, href].first(where: { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) }) {
        // NSTextField shares one field editor between inputs. End-edit callbacks from
        // the old field may fire after the new field has already accepted the click.
        DispatchQueue.main.async { [weak self, weak field] in
          guard let self, let field, self.isShown else { return }
          self.updateFieldBorders(active: field)
        }
        return false
      }
      if !controller.view.bounds.contains(controller.view.convert(event.locationInWindow, from: nil))
        && !trigger.bounds.contains(trigger.convert(event.locationInWindow, from: nil)) { close() }
      return false
    }
    if (owner.window.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
    switch event.keyCode {
    case 53: cancel()
    case 36, 76: save()
    case 48:
      let back = event.modifierFlags.contains(.shift)
      if owner.window.firstResponder === label.currentEditor(), label.currentEditor() != nil {
        if back { close(); owner.window.makeFirstResponder(owner.todoPaneButton) }
        else { owner.window.makeFirstResponder(href) }
      } else if href.currentEditor() != nil {
        owner.window.makeFirstResponder(back ? label : submit)
      } else if back { owner.window.makeFirstResponder(href) }
      else { close(); owner.window.makeFirstResponder(owner.currentTabButton) }
    default: return false
    }
    if isShown { updateFieldBorders() }
    return true
  }

  func save() {
    guard isShown else { return }
    guard let owner, let session, owner.current === session, session.document == document,
      session.store.warning == nil else { close(); return }
    let address = href.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !address.isEmpty else {
      if href.stringValue.isEmpty { owner.window.makeFirstResponder(href) }
      return
    }
    let display = label.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let source = EditableLinks.compose(label: display.isEmpty ? address : display, href: address)
    var node = JSONValue.text(source)
    let blocks = DocumentModel.textBlocks(in: document)
    if !blocks.contains(where: { $0.node.type == "codeBlock" && $0.start <= range.from && range.to <= $0.start + $0.length }) {
      node = DocumentModel.settingMark(node, name: "link", attributes: .object([
        "href": .string(MarkdownLinkSource(source)?.href ?? address), "title": .null, "class": .null,
        "target": .string("_blank"), "rel": .string("noopener noreferrer nofollow")]))
    }
    do {
      let edit = try DocumentModel.replaceFitted(document, from: range.from, to: range.to, with: DocumentSlice(content: [node]))
      close()
      if owner.completeImageInsertion(edit, session: session, before: before) { return }
      let position = EditorSelection(path: [], range: .init(location: 0, length: 0),
        documentRange: DocumentSelection(anchor: edit.caret, head: edit.caret))
      owner.change(edit.document, session: session, rerender: true, afterSelection: position, undoSelection: before)
    } catch { owner.show(error) }
  }
}
