import AppKit

/// The macOS picker accepts Markdown alongside native packages and TextBundle.
final class EditorWelcome: NSView {
  override var isFlipped: Bool { true }
  let heading = NSTextField(labelWithString: NativeLanguage.text("开始写作"))
  let create = WelcomeAction(.create), document = WelcomeAction(.document), folder = WelcomeAction(.folder)
  let firstUseHint = NSTextField(wrappingLabelWithString: "")
  let historyHeading = NSTextField(labelWithString: "")
  let clearHistory: WelcomeRecentButton
  private(set) var recentRows = [WelcomeRecentButton]()
  private weak var owner: NativeApp?
  private var measuredHeight: CGFloat = 390
  override var intrinsicContentSize: NSSize { .init(width: NSView.noIntrinsicMetric, height: measuredHeight) }
  var focusStops: [NSButton] {
    var buttons: [NSButton] = [create, document, folder]
    buttons.append(contentsOf: recentRows)
    if !clearHistory.isHidden { buttons.append(clearHistory) }
    return buttons
  }

  init(_ app: NativeApp) {
    owner = app
    clearHistory = WelcomeRecentButton(app)
    super.init(frame: .zero)
    heading.font = app.typography.ui(26, bold: true)
    heading.textColor = NativeTheme.color("text")
    addSubview(heading)
    let workspaceName = app.workspace.map { $0.lastPathComponent.isEmpty ? $0.path : $0.lastPathComponent }
    for (button, label, command) in [
      (create, "新建文档", #selector(NativeApp.newDocument)),
      (document, "打开文档", #selector(NativeApp.openDocument)),
      (folder, app.workspace == nil ? "打开工作空间" : "切换工作空间", #selector(NativeApp.openWorkspace)),
    ] {
      button.typography = app.typography
      button.title = NativeLanguage.text(label)
      button.setAccessibilityLabel(button.title)
      button.target = app
      button.action = command
      addSubview(button)
    }
    document.detail = "Kangaroo · TextBundle · Markdown"
    document.toolTip = NativeLanguage.text(".kangaroo、.textbundle 或 Markdown（.md、.markdown、.mdown、.mkd）")
    folder.detail = workspaceName.map {
      NativeLanguage.text("当前工作空间：{name}").replacingOccurrences(of: "{name}", with: $0)
    } ?? NativeLanguage.text("选择文件夹，在侧边栏浏览文档")
    folder.toolTip = app.workspace?.path ?? NativeLanguage.text("打开文件夹作为工作空间")
    for button in [create, document, folder] {
      button.toolTip = (button.toolTip ?? button.title) + " (\(button.shortcut))"
      button.setAccessibilityHelp([button.detail, button.shortcut].filter { !$0.isEmpty }.joined(separator: " · "))
    }
    historyHeading.font = app.typography.ui(15, bold: true)
    historyHeading.stringValue = NativeLanguage.current == "en" ? "Recent Documents" : "最近打开"
    historyHeading.textColor = NativeTheme.color("text")
    firstUseHint.identifier = .init("theme-muted")
    firstUseHint.font = app.typography.ui(12)
    firstUseHint.textColor = NativeTheme.readableInk(NativeTheme.color("text-soft"), on: NativeTheme.color("editor-bg-start"))
    firstUseHint.alignment = .center
    addSubview(firstUseHint)
    addSubview(historyHeading)
    addSubview(clearHistory)
    historyHeading.isHidden = true
    clearHistory.isHidden = true
    create.nextKeyView = document
    document.nextKeyView = folder
    refreshHistory()
    NotificationCenter.default.addObserver(self, selector: #selector(didActivate(_:)),
      name: NSApplication.didBecomeActiveNotification, object: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  @objc private func didActivate(_ notification: Notification) {
    if window?.isVisible == true { refreshHistory() }
  }

  func refreshHistory() {
    guard let owner else { return }
    let urls = Array(owner.recentDocumentURLs.prefix(5))
    guard urls != recentRows.compactMap({ $0.item?.url }) else { return }
    let previous = window?.firstResponder as? WelcomeRecentButton
    recentRows.forEach { $0.removeFromSuperview() }
    recentRows = WelcomeRecentItem.items(for: urls).map { WelcomeRecentButton(owner, item: $0) }
    recentRows.forEach { addSubview($0) }
    firstUseHint.isHidden = !urls.isEmpty
    historyHeading.isHidden = urls.isEmpty
    clearHistory.isHidden = urls.isEmpty
    let stops = focusStops
    for (from, to) in zip(stops, stops.dropFirst()) { from.nextKeyView = to }
    stops.last?.nextKeyView = nil
    needsLayout = true
    checking(owner.recentDocuments.pendingURL)
    if let previous {
      let target: NSButton? = recentRows.first { $0.item?.url == previous.item?.url }
      focus(target ?? create)
    }
  }

  func checking(_ url: URL?) {
    for row in recentRows {
      if row.item?.url.path == url?.path { row.status = .checking }
      else if row.status == .checking { row.status = .ready }
    }
  }

  func showUnavailable(_ url: URL) -> Bool {
    guard let row = recentRows.first(where: { $0.item?.url.path == url.path }) else { return false }
    row.status = .unavailable
    return true
  }

  private func focus(_ button: NSButton) {
    if window?.makeFirstResponder(button) == true { button.scrollToVisible(button.bounds) }
  }

  func navigate(_ event: NSEvent, from button: NSButton) -> Bool {
    if owner?.moveBetweenChromeControls(event, from: button) == true { return true }
    guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
    let actions = focusStops
    guard let index = actions.firstIndex(of: button) else { return false }
    switch event.keyCode {
    case 36, 76, 49: if !event.isARepeat { button.performClick(nil) }
    case 123, 126: focus(actions[max(0, index - 1)])
    case 124, 125: focus(actions[min(actions.count - 1, index + 1)])
    case 53:
      owner?.recentDocuments.cancel()
      checking(nil)
      focus(create)
    case 115: focus(create)
    case 119: focus((recentRows.last as NSButton?) ?? folder)
    default: return false
    }
    return true
  }

  override func layout() {
    super.layout()
    let w = min(580, max(1, bounds.width - 2 * min(32, max(12, bounds.width * 0.04))))
    let x = floor((bounds.width - w) / 2)
    let actionWidth = min(w, ceil(create.labelSize.width + 65 + create.shortcutSize.width))
    let wrapped = w < heading.intrinsicContentSize.width + actionWidth + 12
    let h: CGFloat = wrapped ? 80 : 38
    let small = w < 510
    let largeFont = document.typography.uiFontSize > 15
    let rowHeight: CGFloat = largeFont ? 60 : 53
    let english = NativeLanguage.current == "en"
    let hint = small
      ? (english ? "Save once with ⌘S to enable autosave.\nFind a note by name with ⌘P." : "按 ⌘S 首次保存，之后自动保存。用 ⌘P 按名称查找。")
      : (english ? "Choose a location with ⌘S. Later edits save automatically. Use ⌘P to find a note by name."
        : "按 ⌘S 选择保存位置，后续更改会自动保存。用 ⌘P 按名称查找笔记。")
    if firstUseHint.stringValue != hint { firstUseHint.stringValue = hint }
    let hintHeight = ceil(firstUseHint.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: w, height: 300)).height ?? 48)
    let headerHeight: CGFloat = w < historyHeading.intrinsicContentSize.width + clearHistory.clearWidth + 6 ? 60 : 32
    let footerHeight = recentRows.isEmpty ? hintHeight : headerHeight + CGFloat(recentRows.count) * rowHeight
    let rowCardHeight: CGFloat = (w < 260 || largeFont) ? 104 : 92
    let normalCards = small ? 2 * rowCardHeight + 10 : rowCardHeight
    // Keep multiple notes visible when both sidebars are open. In this size
    // the action descriptions remain available in help and tooltips.
    let condensed = recentRows.count >= 2 && bounds.height < h + normalCards + footerHeight + 94
    let compactHeight: CGFloat = condensed ? 56 : rowCardHeight
    let minimumCards = small ? 2 * compactHeight + 10 : compactHeight
    // The editor canvas already scrolls. Grow it on a short window so even
    // the last row is reachable without a second, nested scrolling region.
    let minimum = ceil(32 + h + 16 + minimumCards + 20 + footerHeight)
    if minimum != measuredHeight {
      measuredHeight = minimum
      invalidateIntrinsicContentSize()
    }
    let generous = !small && bounds.height >= h + 229 + footerHeight + 72
    let cardHeight: CGFloat = generous ? 229 : compactHeight
    let width = small ? w : (w - 16) / 2
    // Stacked cards share a text column. Preserve the titles before making room for artwork.
    let hideArt = !generous && width < max(condensed ? 212 : 260,
      max(document.labelSize.width, folder.labelSize.width) + (condensed ? 78 : 100))
    document.hidesArtwork = hideArt
    folder.hidesArtwork = hideArt
    let cards = small ? 2 * cardHeight + 10 : cardHeight
    let y = max(16, floor((bounds.height - h - 16 - cards - 20 - footerHeight) / 2))
    heading.frame = NSRect(x: x, y: y, width: wrapped ? w : w - actionWidth - 12, height: 38)
    create.frame = NSRect(x: wrapped ? x : x + w - actionWidth, y: y + h - 36, width: actionWidth, height: 36)
    document.frame = NSRect(x: x, y: y + h + 16, width: width, height: cardHeight)
    folder.frame = document.frame.offsetBy(dx: small ? 0 : width + 16, dy: small ? cardHeight + 10 : 0)
    let top = folder.frame.maxY + 20
    firstUseHint.frame = NSRect(x: x, y: top, width: w, height: hintHeight)
    let clearWidth = min(w, clearHistory.clearWidth)
    historyHeading.frame = NSRect(x: x + 2, y: top + 5,
      width: max(1, w - (headerHeight > 32 ? 2 : clearWidth + 6)), height: 25)
    clearHistory.frame = NSRect(x: x + w - clearWidth, y: top + headerHeight - 32, width: clearWidth, height: 28)
    for (index, row) in recentRows.enumerated() {
      row.frame = NSRect(x: x, y: top + headerHeight + CGFloat(index) * rowHeight, width: w, height: rowHeight)
    }
  }
}

final class WelcomeAction: ThemedButton {
  enum Kind { case create, document, folder }
  private let kind: Kind
  var typography = EditorTypography()
  var detail = ""
  var hidesArtwork = false { didSet { if oldValue != hidesArtwork { needsDisplay = true } } }
  private var tracking: NSTrackingArea?
  private var hovered = false { didSet { needsDisplay = true } }
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { isEnabled }
  override var intrinsicContentSize: NSSize { .zero }
  private var labelFont: NSFont { typography.ui(kind == .create ? 13 : 16, bold: true) }
  var labelSize: NSSize { (title as NSString).size(withAttributes: [.font: labelFont]) }
  var shortcut: String {
    switch kind {
    case .create: return "⌘N"
    case .document: return "⌘O"
    case .folder: return "⇧⌘O"
    }
  }
  private var shortcutFont: NSFont { typography.ui(12) }
  var shortcutSize: NSSize { (shortcut as NSString).size(withAttributes: [.font: shortcutFont]) }

  init(_ kind: Kind) {
    self.kind = kind
    super.init(frame: .zero)
    isBordered = false
    setButtonType(.momentaryChange)
    identifier = .init("welcome-\(kind)")
  }
  required init?(coder: NSCoder) { fatalError() }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override func keyDown(with event: NSEvent) {
    if let welcome = superview as? EditorWelcome, welcome.navigate(event, from: self) { return }
    super.keyDown(with: event)
  }

  override func draw(_ dirtyRect: NSRect) {
    let primary = kind == .create
    let active = hovered || showsKeyboardFocus || isHighlighted
    let ink = NativeTheme.color("text"), accent = NativeTheme.color("accent")
    let tint = kind == .document ? color(0x559aff) : color(0xe7a343)
    let background = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1),
      xRadius: primary ? 9 : 16, yRadius: primary ? 9 : 16)
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    if primary {
      let fill = NativeTheme.current.isDark ? accent : NativeTheme.color("accent-strong").blended(withFraction: 0.16, of: .black) ?? accent
      (active ? fill.blended(withFraction: 0.10, of: .white) ?? fill : fill).setFill()
      background.fill()
      let string = "＋  " + title
      let text = NativeTheme.contrastingInk(for: fill)
      let attrs: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: text]
      let size = (string as NSString).size(withAttributes: attrs)
      let showHint = bounds.width >= size.width + shortcutSize.width + 32
      let x = (bounds.width - size.width - (showHint ? shortcutSize.width + 12 : 0)) / 2
      string.draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attrs)
      if showHint { drawShortcut(right: bounds.width - x, centerY: bounds.midY, color: text.withAlphaComponent(0.8)) }
      if showsKeyboardFocus {
        text.setStroke()
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 3), xRadius: 7, yRadius: 7)
        ring.lineWidth = 1.5
        ring.stroke()
      }
    } else {
      NSGraphicsContext.saveGraphicsState()
      background.addClip()
      NSColor.white.withAlphaComponent(NativeTheme.current.isDark ? 0.035 : 0.66).setFill()
      background.fill()
      NSGradient(starting: tint.withAlphaComponent(active ? 0.26 : 0.14), ending: tint.withAlphaComponent(0))?
        .draw(in: background, relativeCenterPosition: NSPoint(x: 0, y: -0.52))
      NSGraphicsContext.restoreGraphicsState()
      (active ? tint.withAlphaComponent(0.75) : ink.withAlphaComponent(0.14)).setStroke()
      background.stroke()
      let row = bounds.height < 160, condensed = bounds.height < 72
      if !hidesArtwork {
        drawArt(at: row ? NSPoint(x: condensed ? 33 : 45, y: bounds.midY) : NSPoint(x: bounds.midX, y: 67),
          scale: condensed ? 0.46 : (row ? 0.65 : 1), active: active)
      }
      let x: CGFloat = row ? (hidesArtwork ? 14 : (condensed ? 64 : 86)) : 20
      let y: CGFloat = condensed ? floor(bounds.midY - labelSize.height / 2) : (row ? 14 : 128)
      let width = bounds.width - x - (row ? 14 : 20)
      title.draw(in: NSRect(x: x, y: y, width: width, height: 27),
        withAttributes: [.font: labelFont, .foregroundColor: ink, .paragraphStyle: style])
      if !condensed {
        let detailStyle = NSMutableParagraphStyle()
        detailStyle.lineBreakMode = .byWordWrapping
        (detail as NSString).draw(with: NSRect(x: x, y: y + 29, width: width, height: bounds.height - y - 36),
          options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
          attributes: [.font: typography.ui(13), .foregroundColor: NativeTheme.color("text-soft"), .paragraphStyle: detailStyle])
      }
      if !row || width >= labelSize.width + 12 + shortcutSize.width {
        drawShortcut(right: bounds.width - 16, centerY: row ? y + labelSize.height / 2 : 24,
          color: active ? ink : NativeTheme.color("text-soft"))
      }
      drawKeyboardFocus(radius: 16)
    }
  }

  private func drawShortcut(right: CGFloat, centerY: CGFloat, color: NSColor) {
    shortcut.draw(at: NSPoint(x: right - shortcutSize.width, y: centerY - shortcutSize.height / 2),
      withAttributes: [.font: shortcutFont, .foregroundColor: color])
  }

  private func color(_ rgb: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
      blue: CGFloat(rgb & 255) / 255, alpha: 1)
  }
  private func drawArt(at center: NSPoint, scale: CGFloat, active: Bool) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    context.saveGState()
    defer { context.restoreGState() }
    context.translateBy(x: center.x, y: center.y - (active ? 3 : 0))
    context.scaleBy(x: scale, y: scale)
    func sheet(_ frame: NSRect, _ angle: CGFloat, _ top: Int, _ bottom: Int, lines: Bool = false) {
      context.saveGState()
      defer { context.restoreGState() }
      context.translateBy(x: frame.midX, y: frame.midY)
      context.rotate(by: angle * .pi / 180)
      let box = frame.offsetBy(dx: -frame.midX, dy: -frame.midY)
      let path = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
      context.setShadow(offset: CGSize(width: 0, height: -4), blur: 9, color: NSColor.black.withAlphaComponent(0.16).cgColor)
      NSGradient(starting: color(top), ending: color(bottom))?.draw(in: path, angle: 65)
      context.setShadow(offset: .zero, blur: 0, color: nil)
      NSColor.white.withAlphaComponent(0.5).setStroke()
      path.stroke()
      if lines {
        for (i, width) in [19,35,35,35,24].enumerated() {
          color(i == 0 ? 0x4283ea : 0xa2bcdb).setFill()
          NSRect(x: -17.5, y: CGFloat([13,28,37,46,55][i]) - 35,
            width: CGFloat(width), height: i == 0 ? 5 : 3).fill()
        }
      }
    }
    if kind == .document {
      sheet(NSRect(x: -31, y: -33, width: 55, height: 70), -12, 0x92cfff, 0x337cea)
      sheet(NSRect(x: -22, y: -37, width: 55, height: 70), active ? 14 : 9, 0xffffff, 0xd9eaff, lines: true)
    } else {
      context.rotate(by: -6 * .pi / 180)
      sheet(NSRect(x: -42, y: -28, width: 34, height: 22), 0, 0xffcb61, 0xe28a1c)
      sheet(NSRect(x: -42, y: -20, width: 81, height: 53), 0, 0xffbf51, 0xe28a1c)
      sheet(NSRect(x: -33, y: -21, width: 65, height: 46), active ? 16 : 10, 0xffffff, 0xffe4ad)
      context.concatenate(CGAffineTransform(a: 1, b: 0, c: -0.15, d: 1, tx: 0, ty: 0))
      sheet(NSRect(x: -39, y: -10, width: 84, height: 44), 0, 0xffe49c, 0xffb83d)
    }
  }
}
