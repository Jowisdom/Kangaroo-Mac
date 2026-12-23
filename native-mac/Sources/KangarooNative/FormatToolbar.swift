import AppKit
import KangarooCore

class FormatToolButton: ThemedButton {
  static let side: CGFloat = 32
  var editorTool: String?
  var indicatorColor: NSColor?
  var isSidebarRailControl = false
  private weak var toolbarPanel: FormatPanelPresentation?
  var panelExpanded: Bool { toolbarPanel?.isShown == true }
  func trackPanel(_ panel: FormatPanelPresentation) {
    if let previous = toolbarPanel {
      NotificationCenter.default.removeObserver(self, name: NSPopover.didCloseNotification, object: previous)
    }
    toolbarPanel = panel
    NotificationCenter.default.addObserver(self, selector: #selector(panelClosed(_:)),
      name: NSPopover.didCloseNotification, object: panel)
    setAccessibilityExpanded(true)
    needsDisplay = true
  }
  @objc private func panelClosed(_ notification: Notification) {
    guard let panel = notification.object as? FormatPanelPresentation, panel === toolbarPanel else { return }
    NotificationCenter.default.removeObserver(self, name: NSPopover.didCloseNotification, object: panel)
    toolbarPanel = nil
    setAccessibilityExpanded(false)
    needsDisplay = true
  }
  private var hovered = false
  func focusRailFromMouse() {
    guard isSidebarRailControl else { return }
    window?.makeFirstResponder(self)
    keyboardFocus = false
  }
  override func mouseDown(with event: NSEvent) {
    focusRailFromMouse()
    super.mouseDown(with: event)
  }
  override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
  override var acceptsFirstResponder: Bool { editorTool == nil ? super.acceptsFirstResponder : isEnabled }
  override func keyDown(with event: NSEvent) {
    keyboardFocus = true
    guard let owner = target as? NativeApp,
      owner.navigationKey(event, button: self) || owner.handleFormatToolKey(event, from: self) else { super.keyDown(with: event); return }
  }
  override func keyUp(with event: NSEvent) {
    if let owner = target as? NativeApp, owner.navigationKey(event, button: self) { return }
    super.keyUp(with: event)
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(
      NSTrackingArea(
        rect: bounds,
        options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) {
    hovered = true
    needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    hovered = false
    needsDisplay = true
  }
  override func resignFirstResponder() -> Bool {
    if let owner = target as? NativeApp, owner.armedNavigationButton === self {
      highlight(false); owner.armedNavigationButton = nil
    }
    return super.resignFirstResponder()
  }
  override func draw(_ dirtyRect: NSRect) {
    if isSidebarRailControl {
      drawRailControl(hovered: hovered && isEnabled, keyboardFocus: showsKeyboardFocus)
      return
    }
    if state != .off || panelExpanded || hovered && isEnabled {
      (state != .off || panelExpanded
        ? NativeTheme.color("accent").withAlphaComponent(0.16)
        : NativeTheme.color("panel-hover")).setFill()
      let radius: CGFloat = editorTool == nil ? 9 : 5
      NSBezierPath(roundedRect: editorTool == nil ? bounds.insetBy(dx: 1, dy: 1) : bounds, xRadius: radius, yRadius: radius).fill()
    }
    if editorTool == "heading" {
      NSGraphicsContext.saveGraphicsState()
      let offset = NSAffineTransform()
      offset.translateX(by: -3, yBy: 0)
      offset.concat()
      super.draw(dirtyRect.offsetBy(dx: 3, dy: 0))
      NSGraphicsContext.restoreGraphicsState()
    } else {
      super.draw(dirtyRect)
    }
    if editorTool == "textColor" || editorTool == "textHighlight" {
      let bar = NSRect(x: bounds.midX - 7, y: isFlipped ? bounds.midY + 9 : bounds.midY - 11, width: 14, height: 2)
      let ink = indicatorColor ?? (editorTool == "textColor" ? contentTintColor : nil)
      if let ink {
        ink.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 1, yRadius: 1).fill()
      }
      if editorTool == "textHighlight" {
        NSColor(srgbRed: 136/255, green: 136/255, blue: 136/255, alpha: 68/255).setStroke()
        NSBezierPath(roundedRect: bar.insetBy(dx: 0.5, dy: 0.5), xRadius: 0.5, yRadius: 0.5).stroke()
      }
    }
    if editorTool == "heading" {
      let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 8, weight: .bold), .foregroundColor: contentTintColor ?? NSColor.labelColor]
      ("▾" as NSString).draw(at: NSPoint(x: bounds.maxX - 7, y: bounds.midY - 5), withAttributes: attrs)
    }
    let focused = showsKeyboardFocus
    if focused || panelExpanded {
      let width: CGFloat = focused && editorTool != nil ? 2 : 1
      let radius: CGFloat = editorTool == nil ? 8 : 5 - width / 2
      let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: width / 2, dy: width / 2), xRadius: radius, yRadius: radius)
      ring.lineWidth = width
      NativeTheme.color("accent").setStroke()
      ring.stroke()
    }
  }
  func setToolbarSize(_ side: CGFloat) {
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: side),
      heightAnchor.constraint(equalToConstant: side),
    ])
  }
  private(set) var labelKey: String?
  func applyLabel(_ key: String) {
    labelKey = key
    let localized = NativeLanguage.text(key)
    toolTip = localized
    setAccessibilityLabel(localized)
  }
  func setGlyph(_ symbol: String, label: String) {
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
      .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
    applyLabel(label)
  }
}
/// NSButton retains keyboard/accessibility activation; only its menu appearance is custom.
class PopoverActionButton: NSButton {
  var onPress: (() -> Void)?
  var hovered = false
  var danger = false
  var isPrimaryAction = false
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { isEnabled }
  init(_ title: String, action: @escaping () -> Void) {
    super.init(frame: .zero)
    self.title = title
    onPress = action
    target = self
    self.action = #selector(press)
    isBordered = false
    focusRingType = .none
    setButtonType(.momentaryPushIn)
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc private func press() { onPress?() }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(
      NSTrackingArea(
        rect: bounds,
        options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) {
    hovered = true
    needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    hovered = false
    needsDisplay = true
  }
  override func becomeFirstResponder() -> Bool {
    needsDisplay = true
    return super.becomeFirstResponder()
  }
  override func resignFirstResponder() -> Bool {
    if let owner = target as? NativeApp, owner.armedNavigationButton === self {
      highlight(false); owner.armedNavigationButton = nil
    }
    needsDisplay = true
    return super.resignFirstResponder()
  }
  override func draw(_ dirtyRect: NSRect) {
    let focused = window?.firstResponder === self
    let active = isEnabled && (hovered || focused || state == .on || cell?.isHighlighted == true)
    let accent = NativeTheme.color("accent-strong")
    let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
    if isPrimaryAction {
      let fill = hovered ? accent.withAlphaComponent(0.85) : accent
      fill.setFill()
      shape.fill()
    } else if active {
      (state == .on ? accent.withAlphaComponent(0.14) : NativeTheme.color("menu-hover")).setFill()
      shape.fill()
    }
    if focused {
      (isPrimaryAction ? NativeTheme.contrastingInk(for: accent) : accent).setStroke()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 5, yRadius: 5).stroke()
    }
    let opacity: CGFloat = isEnabled ? 1 : 0.42
    let ink = isPrimaryAction ? NativeTheme.contrastingInk(for: accent)
      : danger ? (NativeTheme.current.isDark ? .systemRed : NSColor(srgbRed: 0.69, green: 0.14, blue: 0.16, alpha: 1))
      : NativeTheme.color("text")
    let font = font ?? .systemFont(ofSize: 13)
    let inset: CGFloat = image == nil ? 10 : 34
    let selectedWidth: CGFloat = state == .on ? 22 : 0
    let style = NSMutableParagraphStyle()
    style.alignment = isPrimaryAction ? .center : .left
    style.lineBreakMode = .byTruncatingTail
    let textHeight = ceil(font.ascender - font.descender + font.leading)
    (title as NSString).draw(
      in: NSRect(x: inset, y: floor((bounds.height - textHeight) / 2),
        width: max(0, bounds.width - inset - 10 - selectedWidth), height: textHeight + 2),
      withAttributes: [.font: font, .foregroundColor: ink.withAlphaComponent(opacity), .paragraphStyle: style])
    if let image {
      let color = danger ? ink : NativeTheme.color("text-soft")
      let icon = image.withSymbolConfiguration(.init(paletteColors: [color])) ?? image
      icon.draw(in: NSRect(x: 10, y: (bounds.height - 15) / 2, width: 15, height: 15),
        from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: true, hints: nil)
    }
    if state == .on {
      drawSymbol("checkmark", in: NSRect(x: bounds.maxX - 22, y: bounds.midY - 6, width: 12, height: 12),
        color: accent.withAlphaComponent(opacity))
    }
  }

  private func drawSymbol(_ name: String, in rect: NSRect, color: NSColor) {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))?
      .withSymbolConfiguration(.init(paletteColors: [color]))?
      .draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
  }
}

extension NativeApp {
  var enabledFormatButtons: [FormatToolButton] {
    guard let stack = formatTools, !stack.isHiddenOrHasHiddenAncestor, (formatWidth?.constant ?? 0) > 0 else { return [] }
    return stack.arrangedSubviews.compactMap { $0 as? FormatToolButton }.filter(\.isEnabled)
  }

  func returnFromFormatToolbar() {
    if let text = focused, documentSelection == nil, selectedTableCells == nil,
      selectedMediaPath == nil, formulaGap == nil {
      // Reassigning an identical range resets NSTextView's moving end on a reversed selection.
      window.makeFirstResponder(text)
    } else {
      restoreSelection(selection() ?? current.flatMap { EditorSelection.initial(in: $0.document) })
    }
  }

  // A long attachment list is one Tab stop. Arrow keys move inside the list.
  var attachmentFocusStops: [NSButton] {
    guard visibleDetailPanel == .attachment else { return [] }
    let row = (window.firstResponder as? AttachmentSidebarButton)
      ?? attachmentRows.first(where: { $0.state == .on }) ?? attachmentRows.first
    let controls: [NSButton?] = [attachmentNewFileButton, attachmentAddButton, row, attachmentCleanupButton]
    return controls.compactMap { $0 }.filter { $0.isEnabled && $0.window === window && !$0.isHiddenOrHasHiddenAncestor }
  }

  var firstDetailFocusStop: NSButton? {
    if let attachment = attachmentFocusStops.first { return attachment }
    return rightRail?.buttons.first { $0.isEnabled && $0.window === window && !$0.isHiddenOrHasHiddenAncestor }
  }

  func moveBetweenChromeControls(_ event: NSEvent, from button: NSButton) -> Bool {
    guard event.keyCode == 48, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
      window.firstResponder === button else { return false }
    let activeTab = currentTabButton
    let otherTabs = tabs.arrangedSubviews.compactMap { $0 as? ThemeTabButton }.filter { $0 !== activeTab }
    var controls: [NSButton] = []
    if let editorWelcome, calendarWorkspace == nil {
      if button === editorWelcome.create, event.modifierFlags.contains(.shift) {
        advanceFocusPastEditor(backward: true)
        return true
      }
      controls += editorWelcome.focusStops
    }
    controls += attachmentFocusStops
    controls += rightRail?.buttons ?? []
    controls += [detailToggleButton, activeTab].compactMap { $0 }
    controls += otherTabs
    controls += [newTabButton].compactMap { $0 }
    controls += navigationStops
    controls = controls.filter { $0.isEnabled && $0.window === window && !$0.isHiddenOrHasHiddenAncestor }
    guard let index = controls.firstIndex(of: button) else { return false }
    let backwards = event.modifierFlags.contains(.shift)
    let next = index + (backwards ? -1 : 1)
    let target = controls.indices.contains(next) ? controls[next] : (backwards ? enabledFormatButtons.last : nil)
    if let target {
      if window.makeFirstResponder(target) { target.scrollToVisible(target.bounds); return true }
      return false
    }
    returnFromFormatToolbar()
    return true
  }

  func handleFormatToolKey(_ event: NSEvent, from button: FormatToolButton) -> Bool {
    if button.editorTool == nil {
      if event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
        window.firstResponder === button, button.isEnabled, attachmentFocusStops.contains(button) {
        switch event.keyCode {
        case 36, 76:
          if !event.isARepeat { button.performClick(nil) }
          return true
        case 53: returnFromFormatToolbar(); return true
        default: break
        }
      }
      return moveBetweenChromeControls(event, from: button)
    }
    let buttons = enabledFormatButtons
    guard button.window?.firstResponder === button,
      let index = buttons.firstIndex(of: button) else { return false }
    let next: Int
    switch event.keyCode {
    case 48:
      let backward = event.modifierFlags.contains(.shift)
      if backward && index == 0 {
        returnFromFormatToolbar()
        return true
      }
      if !backward && index == buttons.count - 1 {
        if let control = firstDetailFocusStop { window.makeFirstResponder(control); control.scrollToVisible(control.bounds) }
        return true
      }
      next = index + (backward ? -1 : 1)
    case 126: next = (index + buttons.count - 1) % buttons.count
    case 125: next = (index + 1) % buttons.count
    case 115: next = 0
    case 119: next = buttons.count - 1
    case 53:
      returnFromFormatToolbar()
      return true
    case 36, 76:
      button.performClick(nil)
      return true
    default: return false
    }
    window.makeFirstResponder(buttons[next])
    buttons[next].scrollToVisible(buttons[next].bounds)
    return true
  }

  func buildFormatTools(_ stack: NSStackView) {
    formatButtons = [:]
    let groups: [[(String, String, String, Selector)]] = [
      [
        ("undo", "撤销 · ⌘Z", "arrow.uturn.backward", #selector(undoEdit)),
        ("redo", "重做 · ⇧⌘Z", "arrow.uturn.forward", #selector(redoEdit)),
      ],
      [
        ("heading", "段落与标题", "textformat.size", #selector(showHeadingPalette(_:))),
        ("bulletList", "项目列表 · ⇧⌘8", "list.bullet", #selector(toggleBulletList)),
        ("orderedList", "编号列表 · ⇧⌘7", "list.number", #selector(toggleOrderedList)),
        ("blockquote", "引用 · ⇧⌘B", "text.quote", #selector(toggleBlockquote)),
        ("taskList", "待办列表 · ⇧⌘9", "checklist", #selector(toggleTaskList)),
      ],
      [
        ("bold", "加粗 · ⌘B", "bold", #selector(bold)),
        ("underline", "下划线 · ⌘U", "underline", #selector(underline)),
        ("strike", "删除线", "strikethrough", #selector(strike)),
        ("textColor", "文字颜色", "textformat", #selector(showTextColors(_:))),
        ("textHighlight", "文字高亮", "highlighter", #selector(showHighlights(_:))),
      ],
      [
        ("table", "插入表格", "tablecells", #selector(showTablePalette(_:))),
        ("link", "插入链接", "link", #selector(showToolbarLink(_:))),
      ],
      [
        ("inline-math", "添加行内公式", "x.squareroot", #selector(toggleInlineMathTool)),
        ("block-math", "添加行间公式", "sum", #selector(toggleBlockMathTool)),
        ("codeBlock", "代码块 · ⌥⌘C", "chevron.left.forwardslash.chevron.right", #selector(toggleCodeBlock)),
        ("insert-date", "插入当前日期", "calendar", #selector(insertCurrentDate)),
      ],
    ]
    stack.spacing = 1
    stack.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
    for (index, group) in groups.enumerated() {
      if index > 0 {
        let gap = NSView()
        let separator = ChromeSeparator(.bottom)
        gap.addSubview(separator)
        separator.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(gap)
        NSLayoutConstraint.activate([
          gap.widthAnchor.constraint(equalToConstant: 28),
          gap.heightAnchor.constraint(equalToConstant: 6),
          separator.centerXAnchor.constraint(equalTo: gap.centerXAnchor),
          separator.centerYAnchor.constraint(equalTo: gap.centerYAnchor),
          separator.widthAnchor.constraint(equalToConstant: 16),
          separator.heightAnchor.constraint(equalToConstant: 1),
        ])
      }
      for (key, title, symbol, selector) in group {
        let button = chromeButton(title, symbol: symbol, action: selector, side: 28)
        button.editorTool = key
        button.image = EditorToolArtwork.image(for: key) ?? button.image
        button.bezelStyle = .recessed
        if ["undo", "redo", "link", "insert-date"].contains(key) {
          button.setButtonType(.momentaryPushIn)
        } else { button.allowsMixedState = true }
        button.identifier = NSUserInterfaceItemIdentifier("format-" + key)
        stack.addArrangedSubview(button)
        formatButtons[key] = button
      }
    }
  }
  // A native text selection is already relative to one block. Walking its
  // ancestors once avoids resolving global positions for every toolbar button.
  private struct LocalFormat {
    let block: JSONValue
    let range: NSRange
    let types: Set<String>
    let heading: Int

    init?(_ app: NativeApp) {
      guard app.documentSelection == nil, app.selectedTableCells == nil, app.selectedMediaPath == nil,
        app.formulaGap == nil, !app.inlineMathSelected, let text = app.focused,
        var node = app.current?.document else { return nil }
      var types = Set<String>()
      var taskLevel: Int?
      for index in text.nodePath {
        guard node.children.indices.contains(index) else { return nil }
        node = node.children[index]
        types.insert(node.type)
        if node.type == "taskItem" { taskLevel = node["attrs"]["headingLevel"].int }
      }
      guard DocumentModel.isTextBlock(node) else { return nil }
      block = node
      range = text.selectedRange()
      self.types = types
      heading = taskLevel ?? (node.type == "heading" ? node["attrs"]["level"].int : 0)
    }
  }

  func refreshFormatTools() {
    (formatPopover as? FormatChoiceMenu)?.refreshValidity()
    (formatPopover as? ToolbarLinkPanel)?.refreshValidity()
    (formatPopover as? ContextLinkDialog)?.refreshValidity()
    if tablePanel != nil { tablePanel?.refreshValidity() }
    let editable = current != nil && current?.store.warning == nil
    let samples = selectedFormatNodes(includeInlineAtoms: true)
    let nodes = samples.filter { $0.type == "text" }
    let local = LocalFormat(self)
    let math = editable && local == nil ? mathToolContext() : nil
    let allowBlocks = editable && (local != nil || canFormatBlocks)
    let marks = ["bold", "italic", "underline", "strike", "textColor", "textHighlight"]
    for (key, button) in formatButtons {
      button.contentTintColor = NativeTheme.color("text-soft")
      button.indicatorColor = nil
      if ["undo", "redo", "link", "insert-date"].contains(key) { button.state = .off }
      if key == "undo" {
        button.isEnabled = current?.undo.canUndo == true
      } else if key == "redo" {
        button.isEnabled = current?.undo.canRedo == true
      } else if key == "inline-math" || key == "block-math" {
        let inline = key == "inline-math"
        let active = inline ? math?.inlineFormula != nil : math?.allFormulas == true
        if let local {
          button.isEnabled = editable && (inline
            ? local.range.length > 0 || local.block.type != "codeBlock"
            : local.block.type == "paragraph")
        } else {
          button.isEnabled = inline ? math?.inlineEnabled == true : math?.blockEnabled == true
        }
        button.state = active ? .on : .off
        let label = (active ? "取消" : "添加") + (inline ? "行内公式" : "行间公式")
        button.applyLabel(label)
      } else if key == "table" {
        let inside = selectedTableContext() != nil || tableContext() != nil
        button.isEnabled = editable && (inside || (local.map { $0.block.type != "codeBlock" } ?? canInsertNativeTable))
        button.state = inside ? .on : .off
        button.applyLabel(inside ? "表格操作" : "插入表格")
      } else if let type = typeForBlockAction(button.action) {
        button.isEnabled = allowBlocks
        button.state = local.map { $0.types.contains(type) ? .on : .off } ?? blockFormatState(type)
      } else if key == "textColor" || key == "textHighlight" {
        let color = selectedPaletteColor(highlight: key == "textHighlight", samples: samples)
        button.isEnabled = editable
        button.state = color.isEmpty ? .off : .on
        button.indicatorColor = RichText.color(color)
      } else if marks.contains(key) {
        button.isEnabled = editable && !nodes.isEmpty
        let count = nodes.filter { $0["marks"].array.contains { $0.type == key } }.count
        button.state = count == 0 ? .off : count == nodes.count ? .on : .mixed
      } else {
        button.isEnabled = editable
      }
      if key == "heading" {
        let level = local?.heading ?? selectedHeadingLevel() ?? 0
        button.state = level > 0 ? .on : .off
        let title = level > 0 ? "段落格式：H\(level)" : "段落格式：正文"
        button.applyLabel(title)
      }
      if !button.isEnabled { button.contentTintColor = NativeTheme.color("text-muted").withAlphaComponent(0.65) }
      else if button.state != .off { button.contentTintColor = NativeTheme.color("accent") }
      button.needsDisplay = true
    }
  }
  func showFormatPopover(_ content: NSViewController, at sender: NSView, size: NSSize) {
    let trigger = sender as? FormatToolButton
    let wasExpanded = trigger?.panelExpanded == true
    formatPopover?.close()
    if wasExpanded { return }
    content.view.wantsLayer = true
    content.view.layer?.backgroundColor = NativeTheme.color("menu-bg").cgColor
    let popover = NSPopover()
    popover.appearance = NSAppearance(named: NativeTheme.current.isDark ? .darkAqua : .aqua)
    popover.behavior = .transient
    popover.animates = false
    popover.contentViewController = content
    popover.contentSize = size
    formatPopover = popover
    popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minX)
    if popover.isShown, trigger?.editorTool != nil { trigger?.trackPanel(popover) }
  }
  func formatPanel(title: String) -> (NSViewController, NSStackView) {
    let controller = NSViewController()
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 8
    controller.view = NSView()
    stack.translatesAutoresizingMaskIntoConstraints = false
    controller.view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -14),
      stack.topAnchor.constraint(equalTo: controller.view.topAnchor, constant: 14),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: controller.view.bottomAnchor, constant: -14),
    ])
    let label = NSTextField(labelWithString: title)
    label.font = .systemFont(ofSize: 12, weight: .semibold)
    label.textColor = NativeTheme.color("text-soft")
    stack.addArrangedSubview(label)
    return (controller, stack)
  }
  @objc func showHeadingPalette(_ sender: NSButton) {
    showChoiceMenu(.heading, sender)
  }
  @objc func showTextColors(_ sender: NSButton) { showChoiceMenu(.textColor, sender) }
  @objc func showHighlights(_ sender: NSButton) { showChoiceMenu(.highlight, sender) }
  private func showChoiceMenu(_ kind: FormatChoiceMenu.Kind, _ sender: NSButton) {
    let previous = formatPopover as? FormatChoiceMenu
    let alreadyOpen = previous?.isShown == true && previous?.kind == kind
    formatPopover?.close()
    guard !alreadyOpen, let session = current, session.store.warning == nil, sender.isEnabled else { return }
    focused?.unmarkText()
    let menu = FormatChoiceMenu(owner: self, session: session, trigger: sender, kind: kind)
    formatPopover = menu
    menu.show()
    (sender as? FormatToolButton)?.trackPanel(menu)
  }
  func showPopoverError(_ text: String, in field: NSTextField, panel: NSViewController, stack: NSStackView) {
    field.stringValue = text
    guard let formatPopover, formatPopover.contentViewController === panel else { return }
    let size = formatPopover.contentSize
    let neededHeight = ceil(stack.fittingSize.height) + 28
    if neededHeight > size.height {
      formatPopover.contentSize = NSSize(width: size.width, height: neededHeight)
    }
  }

  func addPopoverAction(_ button: PopoverActionButton, to stack: NSStackView, width: CGFloat,
    primary: Bool = false
  ) {
    button.isPrimaryAction = primary
    button.font = .systemFont(ofSize: 13, weight: primary ? .semibold : .regular)
    stack.addArrangedSubview(button)
    button.widthAnchor.constraint(equalToConstant: width).isActive = true
    button.heightAnchor.constraint(equalToConstant: 30).isActive = true
  }

  func addPopoverField(_ field: NSTextField, title: String, to stack: NSStackView, width: CGFloat) {
    let label = NSTextField(labelWithString: title)
    label.font = .systemFont(ofSize: 11, weight: .medium)
    label.textColor = NativeTheme.color("text-soft")
    label.setAccessibilityElement(false)
    stack.addArrangedSubview(label)
    stack.setCustomSpacing(3, after: label)
    field.font = .systemFont(ofSize: 13)
    field.setAccessibilityLabel(title)
    stack.addArrangedSubview(field)
    field.widthAnchor.constraint(equalToConstant: width).isActive = true
    field.heightAnchor.constraint(equalToConstant: 26).isActive = true
  }

}

/// Fade only the overflowing edge. The scrollable button geometry and keyboard
/// traversal stay the same in small and full-size windows.
final class FormatToolScrollView: NSScrollView {
  private let fade = CAGradientLayer()
  override func layout() {
    super.layout()
    updateOverflow()
  }
  override func reflectScrolledClipView(_ clip: NSClipView) {
    super.reflectScrolledClipView(clip)
    if clip === contentView { updateOverflow() }
  }
  private func updateOverflow() {
    guard let documentView, contentView.bounds.height > 40 else { return }
    let visible = contentView.documentVisibleRect
    guard documentView.bounds.height > visible.height + 1 else { contentView.layer?.mask = nil; return }
    contentView.wantsLayer = true
    let start = visible.minY > 1
    let end = visible.maxY < documentView.bounds.maxY - 1
    let distance = 22 / visible.height
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fade.frame = contentView.bounds
    fade.startPoint = .init(x: 0.5, y: contentView.isFlipped ? 0 : 1)
    fade.endPoint = .init(x: 0.5, y: contentView.isFlipped ? 1 : 0)
    fade.locations = [0, NSNumber(value: Double(distance)), NSNumber(value: Double(1 - distance)), 1]
    fade.colors = [(start ? NSColor.clear : .black).cgColor, NSColor.black.cgColor, NSColor.black.cgColor,
      (end ? NSColor.clear : .black).cgColor]
    if contentView.layer?.mask !== fade { contentView.layer?.mask = fade }
    CATransaction.commit()
  }
}
