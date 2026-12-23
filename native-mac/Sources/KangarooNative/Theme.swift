import AppKit
import KangarooCore

extension ThemePalette {
  func color(_ key: String) -> NSColor {
    guard let rgba = colors[key], rgba.count == 4 else { return .labelColor }
    return NSColor(srgbRed: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba[3])
  }
}
enum NativeTheme {
  static let preference = "native.theme.v1"
  static var current = ThemePalette.named(NativeRuntime.preferences.string(forKey: preference))
  static func color(_ key: String) -> NSColor { current.color(key) }
  static func drawActiveTab(in rect: NSRect, flipped: Bool) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let shape = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
    shape.addClip()
    color("active-tab-fill").setFill()
    shape.fill()
    color("native-tab-outline").setStroke()
    NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5).stroke()
    color("top-accent").setFill()
    NSRect(x: rect.minX, y: flipped ? rect.maxY - 2 : rect.minY,
      width: rect.width, height: 2).fill()
  }

  static var editorDivider: NSColor {
    color("text-soft").withAlphaComponent(current.isDark ? 0.30 : 0.24)
  }
  private static func luminance(_ color: NSColor) -> CGFloat {
    guard let srgb = color.usingColorSpace(.sRGB) else { return 0 }
    return TextContrast.luminance(srgb.redComponent, srgb.greenComponent, srgb.blueComponent)
  }
  static func contrast(_ ink: NSColor, on background: NSColor) -> CGFloat {
    TextContrast.ratio(luminance(ink), luminance(background))
  }
  /// Evaluate a translucent control against the surface actually behind it.
  static func composite(_ fill: NSColor, over background: NSColor) -> NSColor {
    guard let front = fill.usingColorSpace(.sRGB), let back = background.usingColorSpace(.sRGB)
    else { return background }
    let a = front.alphaComponent
    return NSColor(srgbRed: front.redComponent * a + back.redComponent * (1 - a),
      green: front.greenComponent * a + back.greenComponent * (1 - a),
      blue: front.blueComponent * a + back.blueComponent * (1 - a), alpha: 1)
  }
  static func readableInk(_ preferred: NSColor, on surface: NSColor, minimum: CGFloat = 4.5) -> NSColor {
    if contrast(preferred, on: surface) >= minimum { return preferred }
    let fallback = contrastingInk(for: surface)
    for step in 1...9 {
      if let ink = preferred.blended(withFraction: CGFloat(step) / 10, of: fallback),
        contrast(ink, on: surface) >= minimum { return ink }
    }
    return fallback
  }
  static var calendarSelectionInk: NSColor {
    let surface = composite(color("sidebar-tab-active-end"), over: color("editor-bg-start"))
    return readableInk(color("accent-contrast"), on: surface)
  }
  static func contrastingInk(for color: NSColor) -> NSColor {
    TextContrast.prefersBlack(on: luminance(color)) ? .black : .white
  }
}

/// Uses the same macOS palette as the web app, painted by Core Animation.
final class ThemeTabButton: ThemedButton, NSDraggingSource {
  static let height: CGFloat = 26
  static let preferredWidth: CGFloat = 180
  static let minimumWidth: CGFloat = 100
  override var mouseDownCanMoveWindow: Bool { false }
  override func keyDown(with event: NSEvent) {
    if owner?.moveBetweenChromeControls(event, from: self) == true { return }
    super.keyDown(with: event)
  }
  weak var owner: NativeApp?
  weak var session: Session?
  private let closeControl = BorderlessButton()
  private var dropAfter: Bool?
  static let pasteboardType = NSPasteboard.PasteboardType("com.wisdom.kangaroo.native-tab")
  private var hovered = false
  override var intrinsicContentSize: NSSize {
    NSSize(width: Self.preferredWidth, height: Self.height)
  }
  private var trailingTitleSpace: CGFloat { session?.dirty == true ? 36 : 26 }
  func configureTabControls() {
    closeControl.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: NativeLanguage.text("关闭标签页"))?
      .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .medium))
    closeControl.isBordered = false
    closeControl.imagePosition = .imageOnly
    closeControl.target = self
    closeControl.action = #selector(closeTab)
    closeControl.toolTip = NativeLanguage.text("关闭标签页")
    refreshCloseLabel()
    addSubview(closeControl)
    registerForDraggedTypes([Self.pasteboardType])
  }
  override func layout() {
    super.layout()
    closeControl.frame = NSRect(
      x: bounds.width - 24, y: (bounds.height - 20) / 2, width: 20, height: 20)
  }
  func refreshCloseLabel() {
    closeControl.setAccessibilityLabel(NativeLanguage.text("关闭标签页") + " " + title)
  }
  @objc private func closeTab() { if let session { owner?.closeTab(session) } }
  override func menu(for event: NSEvent) -> NSMenu? {
    session.flatMap { owner?.tabMenu(for: $0) }
  }
  override func otherMouseUp(with event: NSEvent) {
    if event.buttonNumber == 2 { closeTab() } else { super.otherMouseUp(with: event) }
  }
  private var dragOrigin: NSPoint?
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {
    dragOrigin = nil
    guard isEnabled, window != nil, !event.modifierFlags.contains(.control) else { return }
    keyboardFocus = false
    // Switching may scroll the tab strip or move focus. Commit the original hit
    // once, independent of where (or whether) AppKit delivers mouse-up.
    dragOrigin = event.locationInWindow
    _ = sendAction(action, to: target)
  }
  override func mouseUp(with event: NSEvent) { dragOrigin = nil }
  override func mouseDragged(with event: NSEvent) {
    guard let origin = dragOrigin, let session, !session.pinned, window != nil else { return }
    let point = event.locationInWindow
    guard hypot(point.x - origin.x, point.y - origin.y) > 5 else { return }
    dragOrigin = nil
    guard let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return }
    let pasteboard = NSPasteboardItem()
    pasteboard.setString(session.tabID, forType: Self.pasteboardType)
    let item = NSDraggingItem(pasteboardWriter: pasteboard)
    cacheDisplay(in: bounds, to: bitmap)
    let image = NSImage(size: bounds.size)
    image.addRepresentation(bitmap)
    item.setDraggingFrame(bounds, contents: image)
    beginDraggingSession(with: [item], event: event, source: self)
  }
  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    context == .withinApplication ? .move : []
  }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard let source = sender.draggingSource as? ThemeTabButton, source.owner === owner,
      let first = source.session, let second = session, first !== second, !first.pinned,
      !second.pinned
    else { return [] }
    dropAfter = convert(sender.draggingLocation, from: nil).x >= bounds.midX
    needsDisplay = true
    return .move
  }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    if let source = sender.draggingSource as? ThemeTabButton, source.owner === owner,
      source.session?.pinned == false {
      owner?.tabScroll.scrollDrag(at: sender.draggingLocation)
    }
    return draggingEntered(sender)
  }
  override func draggingExited(_ sender: NSDraggingInfo?) {
    dropAfter = nil
    needsDisplay = true
  }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard draggingEntered(sender) == .move, let source = sender.draggingSource as? ThemeTabButton,
      let first = source.session, let second = session
    else { return false }
    let after = dropAfter ?? false
    dropAfter = nil
    return owner?.moveTab(first, before: second, placeAfter: after) ?? false
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(
      NSTrackingArea(
        rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self))
  }
  override func mouseEntered(with event: NSEvent) {
    hovered = true
    needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    hovered = false
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    if state == .on {
      NativeTheme.drawActiveTab(in: bounds, flipped: isFlipped)
    } else if hovered {
      NativeTheme.color("top-hover").setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
    if showsKeyboardFocus {
      NativeTheme.color("top-accent").setStroke()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).stroke()
    }
    if let after = dropAfter {
      NativeTheme.color("top-accent").setFill()
      NSBezierPath(
        rect: NSRect(x: after ? bounds.width - 2 : 0, y: 0, width: 2, height: bounds.height)
      ).fill()
    }
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font ?? NSFont.systemFont(ofSize: 13),
      .foregroundColor: NativeTheme.color("top-text"),
      .paragraphStyle: paragraph,
    ]
    let color = NativeTheme.color(state == .on ? "top-text" : "top-secondary")
    func symbol(_ name: String, x: CGFloat) {
      NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
        NSImage.SymbolConfiguration(hierarchicalColor: color))?.draw(
          in: NSRect(x: x, y: (bounds.height - 14) / 2, width: 14, height: 14))
    }
    symbol(session?.pinned == true ? "pin.fill" : "doc.text", x: 7)
    if session?.dirty == true {
      NativeTheme.color("top-accent").setFill()
      NSBezierPath(
        ovalIn: NSRect(
          x: bounds.width - 32, y: (bounds.height - 5) / 2,
          width: 5, height: 5)
      ).fill()
    }
    closeControl.contentTintColor = color
    let height = (title as NSString).size(withAttributes: attributes).height
    (title as NSString).draw(
      in: NSRect(
        x: 25, y: (bounds.height - height) / 2,
        width: max(0, bounds.width - 25 - trailingTitleSpace), height: height),
      withAttributes: attributes)
  }
}

extension NativeApp {
  func themeMenu() -> NSMenuItem {
    let item = NSMenuItem(title: NativeLanguage.text("主题"), action: nil, keyEquivalent: "")
    let menu = NSMenu(title: NativeLanguage.text("主题"))
    for theme in ThemePalette.all {
      let option = menu.addItem(
        withTitle: NativeLanguage.text(theme.name), action: #selector(selectTheme(_:)), keyEquivalent: "")
      option.representedObject = theme.id
      option.target = self
    }
    item.submenu = menu
    return item
  }
  @objc func selectTheme(_ item: NSMenuItem) {
    guard let id = item.representedObject as? String else { return }
    applyTheme(id, persist: true)
  }
  func themeSurface(_ view: NSView, _ top: String, _ bottom: String? = nil) {
    themedSurfaces.append((view, top, bottom ?? top))
  }
  func paintTheme(skipEditor: Bool = false) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let palette = NativeTheme.current
    for (view, top, bottom) in themedSurfaces {
      view.wantsLayer = true
      let gradient: CAGradientLayer
      if let existing = view.layer?.sublayers?.first(where: { $0.name == "KangarooTheme" })
        as? CAGradientLayer
      {
        gradient = existing
      } else {
        gradient = CAGradientLayer()
        gradient.name = "KangarooTheme"
        gradient.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.insertSublayer(gradient, at: 0)
      }
      gradient.frame = view.bounds
      gradient.startPoint = CGPoint(x: 0.5, y: view.isFlipped ? 0 : 1)
      gradient.endPoint = CGPoint(x: 0.5, y: view.isFlipped ? 1 : 0)
      gradient.colors = [palette.color(top).cgColor, palette.color(bottom).cgColor]
    }
    updateThemeArtwork()
    window.backgroundColor = palette.color("top-bg")
    func tint(_ view: NSView, scope: String = "") {
      if view.superview === editorPage && (skipEditor || view.isHidden) { return }
      if let card = view as? NativeMediaCard, card.kind == "pdf" { card.updateAppearance(); return }
      if let pane = view as? PomodoroPane { pane.theme(); return }
      let scope =
        view.identifier?.rawValue == "theme-left"
        ? "left-" : view.identifier?.rawValue == "theme-right" ? "right-" : scope
      if view.identifier?.rawValue == "theme-left" {
        view.appearance = NSAppearance(
          named: palette.isDark ? .darkAqua : .aqua)
      }
      if let button = view as? NSButton, !(button is FormatToolButton) {
        button.contentTintColor = palette.color(scope + "text-soft")
      }
      if let button = view as? FormatToolButton, button.identifier?.rawValue.hasPrefix("format-") != true {
        button.contentTintColor = button === pomodoroPaneButton && button.state == .on ? palette.color("accent") : palette.color(scope + "text-soft")
        button.needsDisplay = true
      }
      if let field = view as? NSTextField, !field.isEditable, field.identifier?.rawValue != "todo-formatted-label" {
        field.textColor = palette.color(scope + "text")
        if field.identifier?.rawValue == "theme-muted" { field.textColor = palette.color(scope + "text-soft") }
        if field.identifier?.rawValue == "todo-overdue-heading" { field.textColor = palette.color("danger") }
      }
      if view is SidebarRowButton || view is ChromeSeparator || view is TodoModeButton || view is RailUtilityDivider { view.needsDisplay = true }
      for child in view.subviews { tint(child, scope: scope) }
    }
    if let content = window.contentView { tint(content) }
    status.textColor = palette.color("top-text")
    if !skipEditor { textViews.forEach(styleEditorSelection) }
    refreshFormatTools()
    searchSidebar.table.reloadData()
  }
  // Keep the system highlight choice while allowing the document surface to show through it.
  static var editorSelectionColor: NSColor {
    NativeTheme.current.id == "dark-pure-black" ? NSColor(srgbRed: 30/255, green: 66/255, blue: 112/255, alpha: 1)
      : systemSelectionColor
  }
  private static let systemSelectionColor = NSColor(name: nil) { appearance in
    var system = NSColor.selectedTextBackgroundColor
    appearance.performAsCurrentDrawingAppearance {
      system = NSColor.selectedTextBackgroundColor.usingColorSpace(.sRGB) ?? system
    }
    if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
      return system.withAlphaComponent(0.8)
    }
    let alpha: CGFloat = 0.6
    // In Aqua the system supplies its highlight already composited on white.
    func removeWhite(_ component: CGFloat) -> CGFloat { max(0, (component - (1 - alpha)) / alpha) }
    return NSColor(srgbRed: removeWhite(system.redComponent), green: removeWhite(system.greenComponent),
      blue: removeWhite(system.blueComponent), alpha: alpha)
  }

  func styleEditorSelection(_ text: BlockTextView) {
    let palette = NativeTheme.current
    let caret = palette.color("accent")
    if let background = text.cellBackground, NativeTheme.contrast(caret, on: background) < 3 {
      text.insertionPointColor = NativeTheme.contrastingInk(for: background)
    } else { text.insertionPointColor = caret }
    text.selectedTextAttributes = [.backgroundColor: Self.editorSelectionColor]
    // Link temporary attributes must not override the per-run theme/explicit colors.
    text.linkTextAttributes = [.cursor: NSCursor.pointingHand]
  }
  func applyTheme(_ id: String, persist: Bool) {
    focused?.unmarkText()
    let searchRange = (searchSidebar.input.currentEditor() as? NSTextView)?.selectedRange()
    let caret = selection()
    let scroll = editorScroll.contentView.bounds.origin
    let typing = focused?.typingAttributes[.sourceNode] as? Data
    NativeTheme.current = ThemePalette.named(id)
    if persist { themeDefaults.set(NativeTheme.current.id, forKey: NativeTheme.preference) }
    NSApp.appearance = NSAppearance(named: NativeTheme.current.isDark ? .darkAqua : .aqua)
    window.appearance = NSApp.appearance
    formatPopover?.close()
    MathRendering.cache.removeAllObjects()
    render()
    restoreSelection(caret)
    if let typing, let node = try? JSONDecoder().decode(JSONValue.self, from: typing),
      let text = focused
    {
      text.typingAttributes = text.attributes(for: node)
    }
    window.contentView?.layoutSubtreeIfNeeded()
    editorScroll.contentView.scroll(to: scroll)
    editorScroll.reflectScrolledClipView(editorScroll.contentView)
    if let range = searchRange, !searchSidebar.view.isHidden {
      window.makeFirstResponder(searchSidebar.input)
      if let field = searchSidebar.input.currentEditor() as? NSTextView, NSMaxRange(range) <= field.string.utf16.count {
        field.setSelectedRange(range)
      }
    }
    paintTheme()
    calendarWorkspace?.updateTheme()
  }
}

/// Decorative layers use the same bundled artwork as v3.0. Keep them below
/// document content and out of hit testing, focus order and accessibility.
final class ThemeArtwork: NSImageView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  static func install(_ name: String, in parent: NSView, below content: NSView,
    size: NSSize, trailing: CGFloat? = nil, top: CGFloat? = nil) -> ThemeArtwork {
    let view = ThemeArtwork()
    view.translatesAutoresizingMaskIntoConstraints = false
    view.setAccessibilityElement(false)
    view.imageScaling = .scaleProportionallyUpOrDown
    view.imageAlignment = .alignBottom
    var folder = Bundle.main.resourceURL?.appendingPathComponent("theme-assets/luoxiaohei")
    #if DEBUG
    folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("theme-assets/luoxiaohei")
    #endif
    if let file = folder?.appendingPathComponent(name), let image = NSImage(contentsOf: file) {
      if name == "scene-2.png" {
        let tile = NSRect(x: 0, y: image.size.height * 2 / 3,
          width: image.size.width / 2, height: image.size.height / 3)
        view.image = NSImage(size: size, flipped: false) { rect in
          image.draw(in: rect, from: tile, operation: .sourceOver, fraction: 0.84)
          return true
        }
      } else {
        view.image = image
        view.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      }
    }
    parent.addSubview(view, positioned: .below, relativeTo: content)
    NSLayoutConstraint.activate([
      view.widthAnchor.constraint(equalToConstant: size.width),
      view.heightAnchor.constraint(equalToConstant: size.height),
      trailing.map { view.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -$0) }
        ?? view.centerXAnchor.constraint(equalTo: parent.centerXAnchor),
      top.map { view.topAnchor.constraint(equalTo: parent.topAnchor, constant: $0) }
        ?? view.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
    ])
    return view
  }
}

extension NativeApp {
  func updateThemeArtwork() {
    guard NativeTheme.current.id == "light-luoxiaohei" else {
      for view in themeArtwork { view.animates = false; view.removeFromSuperview() }
      themeArtwork.removeAll()
      return
    }
    guard themeArtwork.isEmpty, let tree = workspaceScroll, let sidebar = tree.superview,
      let center = editorScroll.superview else { return }
    themeArtwork = [
      .install("sidebar-gif-transparent.gif", in: sidebar, below: tree,
        size: NSSize(width: 104, height: 104)),
      .install("scene-2.png", in: center, below: editorScroll,
        size: NSSize(width: 168, height: 138), trailing: 24, top: 8),
      .install("editor-gif-transparent.gif", in: center, below: editorScroll,
        size: NSSize(width: 128, height: 128), trailing: 52)
    ]
  }
}
