import AppKit
import KangarooCore

extension NativeApp {
  func showContextLinkEditor(_ context: LinkActionContext) {
    guard (try? validateLinkMutation(context)) != nil else { return }
    formatPopover?.close()
    if let path = context.nodePath { selectMedia(path) } else { applyDocumentSelection(context.link.range) }
    let dialog = ContextLinkDialog(owner: self, context: context)
    formatPopover = dialog
    dialog.show()
  }
}

final class ContextLinkDialog: NSObject, FormatPanelPresentation {
  private weak var owner: NativeApp?
  private let context: LinkActionContext
  private let controller = NSViewController()
  private let card = FlippedView()
  let name = ToolbarLinkField()
  let destination = ToolbarLinkField()
  private let cancelButton = BorderlessButton(title: NativeLanguage.text("取消"), target: nil, action: nil)
  private let saveButton = BorderlessButton(title: NativeLanguage.text("保存"), target: nil, action: nil)
  private var monitor: Any?
  var isShown: Bool { controller.isViewLoaded && controller.view.superview != nil }
  var contentViewController: NSViewController? { controller }
  var contentSize: NSSize {
    get { card.frame.size }
    set { card.setFrameSize(newValue) }
  }

  init(owner: NativeApp, context: LinkActionContext) {
    self.owner = owner
    self.context = context
    super.init()
    let shade = NSVisualEffectView()
    shade.material = .hudWindow
    shade.blendingMode = .withinWindow
    shade.state = .active
    controller.view = shade
    shade.wantsLayer = true
    let tint = NSView()
    tint.wantsLayer = true
    tint.layer?.backgroundColor = NativeTheme.color("modal-overlay").cgColor
    tint.autoresizingMask = [.width, .height]
    shade.addSubview(tint)
    shade.addSubview(card)
    card.wantsLayer = true
    card.layer?.cornerRadius = 22
    card.layer?.borderWidth = 1
    card.layer?.borderColor = NativeTheme.color("button-border").cgColor
    card.layer?.backgroundColor = NativeTheme.color("menu-bg").cgColor
    card.layer?.shadowColor = NSColor.black.cgColor
    card.layer?.shadowOpacity = 0.34
    card.layer?.shadowRadius = 30
    card.layer?.shadowOffset = CGSize(width: 0, height: -22)
    card.setAccessibilityElement(true)
    card.setAccessibilityRole(.group)
    card.setAccessibilitySubrole(.dialog)
    card.setAccessibilityLabel(NativeLanguage.text("编辑链接"))
    card.frame.size = NSSize(width: 560, height: 281.796875)
    func caption(_ text: String, at y: CGFloat, heading: Bool = false) {
      let field = NSTextField(labelWithString: text)
      field.font = .systemFont(ofSize: heading ? 20 : 13, weight: heading ? .bold : .regular)
      field.textColor = NativeTheme.color(heading ? "text" : "text-muted")
      field.frame = NSRect(x: 23, y: y, width: 514, height: heading ? 28 : 20.1484375)
      card.addSubview(field)
    }
    caption("编辑链接", at: 23, heading: true)
    caption("显示名称", at: 63)
    caption("目标路径", at: 138.6484375)
    let href = context.link.href
    let displayPath = href.lowercased().hasPrefix("file:") ? URL(string: href)?.path ?? href : href
    for (field, title, value, y) in [(name, "显示名称", context.link.label, 89.1484375), (destination, "目标路径", displayPath, 164.796875)] {
      let cell = ToolbarLinkFieldCell(textCell: value)
      cell.horizontalPadding = 12
      field.cell = cell
      field.isEditable = true
      field.isSelectable = true
      field.usesSingleLineMode = true
      field.isBordered = false
      field.drawsBackground = false
      field.font = .systemFont(ofSize: 13)
      field.textColor = NativeTheme.color("text")
      field.wantsLayer = true
      field.layer?.cornerRadius = 12
      field.layer?.borderWidth = 1
      field.focusRingType = .none
      field.autoresizingMask = [.width]
      field.frame = NSRect(x: 23, y: y, width: 514, height: 37.5)
      field.setAccessibilityLabel(title)
      field.onFocus = { [weak self, weak field] in self?.updateFocus(field) }
      card.addSubview(field)
    }
    for (button, x, action) in [(cancelButton, 351.0, #selector(cancel)), (saveButton, 449.0, #selector(save))] {
      button.target = self
      button.action = action
      button.isBordered = false
      button.font = .systemFont(ofSize: 13, weight: .semibold)
      let accent = NativeTheme.color("accent-strong")
      if button === saveButton {
        button.wantsLayer = true
        button.layer?.backgroundColor = accent.cgColor
        button.layer?.cornerRadius = 8
      }
      button.attributedTitle = NSAttributedString(string: button.title, attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
        .foregroundColor: button === saveButton ? NativeTheme.contrastingInk(for: accent) : NativeTheme.color("text")])
      button.frame = NSRect(x: x, y: 220.296875, width: 88, height: 38.5)
      button.autoresizingMask = [.minXMargin]
      card.addSubview(button)
    }
    updateFocus(nil)
  }
  private func updateFocus(_ focused: NSTextField?) {
    let border = NativeTheme.color("button-border"), accent = NativeTheme.color("accent")
    for field in [name, destination] {
      let active = field === focused
      field.layer?.borderColor = (active ? NativeTheme.color("native-dialog-input-focus") : border).cgColor
      field.layer?.shadowColor = accent.cgColor
      field.layer?.shadowOpacity = active ? 0.12 : 0
      field.layer?.shadowRadius = 2
      field.layer?.shadowOffset = .zero
    }
  }
  func show() {
    guard let window = owner?.window, let host = window.contentView else { return }
    host.addSubview(controller.view, positioned: .above, relativeTo: nil)
    layout()
    NotificationCenter.default.addObserver(self, selector: #selector(layout), name: NSWindow.didResizeNotification, object: window)
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
      self?.handle(event) == true ? nil : event
    }
    window.makeFirstResponder(name)
    name.selectText(nil)
    updateFocus(name)
  }
  @objc private func layout() {
    guard let host = controller.view.superview else { return }
    controller.view.frame = host.bounds
    let size = NSSize(width: min(560, max(1, host.bounds.width - 48)), height: 281.796875)
    card.frame = NSRect(x: (host.bounds.width - size.width) / 2, y: (host.bounds.height - size.height) / 2,
      width: size.width, height: size.height)
  }
  func refreshValidity() {
    if isShown && (owner?.current !== context.session || context.session.document != context.document) { close() }
  }
  private func handle(_ event: NSEvent) -> Bool {
    guard let window = owner?.window, event.window === window else { return false }
    if event.type == .leftMouseDown {
      if !card.bounds.contains(card.convert(event.locationInWindow, from: nil)) { cancel(); return true }
      return false
    }
    if (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
    switch event.keyCode {
    case 53: cancel()
    case 36, 76: window.firstResponder === cancelButton ? cancel() : save()
    case 48:
      let controls: [NSView] = [name, destination, cancelButton, saveButton]
      let index = name.currentEditor() != nil ? 0 : destination.currentEditor() != nil ? 1 : controls.firstIndex { $0 === window.firstResponder } ?? 0
      let next = (index + (event.modifierFlags.contains(.shift) ? 3 : 1)) % controls.count
      window.makeFirstResponder(controls[next])
      updateFocus(controls[next] as? NSTextField)
    default: return false
    }
    return true
  }
  func close() {
    if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    NotificationCenter.default.removeObserver(self)
    controller.view.removeFromSuperview()
  }
  @objc func cancel() {
    close()
    owner?.window.makeFirstResponder(nil)
  }
  @objc func save() {
    guard isShown, let owner else { return }
    for field in [name, destination] where field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      owner.window.makeFirstResponder(field)
      return
    }
    let label = name.stringValue, path = destination.stringValue
    close()
    owner.performAfterAutomaticSaves {
      do { try owner.editContextLink(self.context, name: label, destination: path) }
      catch { owner.show(error) }
      owner.window.makeFirstResponder(nil)
    }
  }
}
