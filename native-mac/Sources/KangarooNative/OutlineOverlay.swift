import AppKit

/// Native drawer above the editor viewport, independent of the split view's panes.
final class OutlineOverlay: NSView, NSTableViewDataSource, NSTableViewDelegate {
  private(set) var headings: [OutlineHeading] = []
  private(set) var visibleHeadings: [OutlineHeading] = []
  private(set) var activePath: [Int]?
  private var collapsedByTab: [String: Set<OutlineHeading>] = [:]
  private var documentID: String?
  private var parents = Set<OutlineHeading>()
  private var collapsed: Set<OutlineHeading> {
    get { documentID.flatMap { collapsedByTab[$0] } ?? [] }
    set { if let documentID { collapsedByTab[documentID] = newValue.isEmpty ? nil : newValue } }
  }
  var settings = OutlineAppearance.load() {
    didSet { needsLayout = true; themeChanged() }
  }
  var onJump: ((OutlineHeading) -> Void)?
  var onDismiss: (() -> Void)?
  let miniature = OutlineMiniature()
  let drawer = OutlineFace()
  let table = NSTableView()
  let toggleAll = FormatToolButton()
  private let scroll = NSScrollView()
  private let header = NSView()
  private let tint = NSView()
  private let separator = ChromeSeparator(.bottom)
  private let empty = NSTextField(wrappingLabelWithString: NativeLanguage.text("当前文档还没有标题，写下 # 标题 后这里就会显示大纲。"))
  private var isPinned = false
  private var isPeeking = false
  private var ignoreHover = false
  private var hoverWork: DispatchWorkItem?
  private var layoutSize = NSSize.zero
  private var layoutSettings: OutlineAppearance?
  var isExpanded: Bool { documentID != nil && (isPinned || isPeeking) }
  override var isFlipped: Bool { true }

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    let material = NSVisualEffectView()
    material.material = .popover
    material.blendingMode = .withinWindow
    material.state = .active
    for view in [material, tint] {
      view.frame = drawer.bounds
      view.autoresizingMask = [.width, .height]
      drawer.addSubview(view)
    }
    tint.wantsLayer = true
    drawer.wantsLayer = true
    drawer.layer?.masksToBounds = true
    drawer.layer?.cornerRadius = 10
    drawer.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
    drawer.layer?.borderWidth = 1
    drawer.isHidden = true
    addSubview(drawer)
    addSubview(miniature)
    miniature.target = self
    miniature.action = #selector(togglePinned)
    miniature.onFocus = { [weak self] in
      guard NSApp.currentEvent?.type == .keyDown else { return }
      self?.setHover(true)
    }
    miniature.setAccessibilityLabel(NativeLanguage.text("展开大纲"))
    miniature.toolTip = NativeLanguage.text("展开大纲")
    miniature.isHidden = true

    let headerTitle = NSTextField(labelWithString: NativeLanguage.text("大纲"))
    headerTitle.font = .systemFont(ofSize: 13, weight: .semibold)
    headerTitle.frame = NSRect(x: 14, y: 18, width: 72, height: 18)
    header.addSubview(headerTitle)
    separator.autoresizingMask = [.width, .height]
    header.addSubview(separator)
    toggleAll.target = self
    toggleAll.action = #selector(toggleAllBranches)
    toggleAll.setButtonType(.momentaryChange)
    toggleAll.isBordered = false
    header.addSubview(toggleAll)
    drawer.addSubview(header)

    table.addTableColumn(NSTableColumn(identifier: .init("outline-heading")))
    table.headerView = nil
    table.focusRingType = .none
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.intercellSpacing = .zero
    table.rowHeight = 32
    table.style = .plain
    table.backgroundColor = .clear
    table.selectionHighlightStyle = .none
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(NativeLanguage.text("文档大纲"))
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.contentView.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    drawer.addSubview(scroll)
    empty.font = .systemFont(ofSize: 13)
    empty.maximumNumberOfLines = 3
    drawer.addSubview(empty)
    refreshRows()
    themeChanged()
  }
  required init?(coder: NSCoder) { fatalError() }

  func handleWindowEvent(_ event: NSEvent) -> Bool {
    guard isExpanded, let window, window.attachedSheet == nil else { return false }
    switch event.type {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      // Keep dispatching this same click to the editor, scrollbar or sidebar.
      if !containsOutline(convert(event.locationInWindow, from: nil)) {
        dismiss(ignoreHover: false)
      }
    case .keyDown where event.keyCode == 53:
      guard (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
      dismiss()
      return true
    default: break
    }
    return false
  }

  func windowResignedKey() {
    // An activeInKeyWindow tracking area can miss the exit when switching apps.
    if isExpanded && !isPinned { dismiss(ignoreHover: false) }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved,
      .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { trackPointer(event) }
  override func mouseMoved(with event: NSEvent) { trackPointer(event) }
  override func mouseExited(with event: NSEvent) {
    ignoreHover = false
    setHover(false)
  }
  private func trackPointer(_ event: NSEvent) {
    guard documentID != nil else { return }
    let overOutline = containsOutline(convert(event.locationInWindow, from: nil))
    if !overOutline { ignoreHover = false }
    setHover(overOutline && !ignoreHover)
  }
  private func containsOutline(_ point: NSPoint) -> Bool {
    (!miniature.isHidden && miniature.frame.contains(point)) || (isExpanded && drawer.frame.contains(point))
  }
  func setHover(_ active: Bool) {
    if active {
      hoverWork?.cancel()
      hoverWork = nil
      let expanded = isExpanded
      isPeeking = true
      if !expanded { showDrawer(animated: true) }
    } else if isPeeking && hoverWork == nil {
      let work = DispatchWorkItem { [weak self] in
        guard let self else { return }
        self.hoverWork = nil
        self.isPeeking = false
        if !self.isPinned { self.showDrawer(animated: true) }
      }
      hoverWork = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    guard bounds.contains(local) else { return nil }
    // Once open, only the edge gutter toggles the drawer. The covered miniature
    // must never intercept a click on a title or on the list's scrollbar.
    if !miniature.isHidden, miniature.frame.contains(local), !isExpanded || local.x >= bounds.maxX - 8 {
      return miniature
    }
    if isExpanded, drawer.frame.contains(local) { return drawer.hitTest(local) }
    return nil
  }

  override func layout() {
    super.layout()
    layoutMiniature()
    if layoutSize != bounds.size || layoutSettings != settings {
      layoutSize = bounds.size
      layoutSettings = settings
      showDrawer(animated: false)
    }
  }
  private var drawerHeight: CGFloat { max(0, bounds.height - 24) * CGFloat(settings.height) / 100 }
  private var openFrame: NSRect {
    let width = max(0, min(340, bounds.width - 24))
    return NSRect(x: bounds.width - width, y: (bounds.height - drawerHeight) / 2,
      width: width, height: drawerHeight)
  }
  private func layoutMiniature() {
    let width = 8 + 34 * CGFloat(settings.lineLength) / 100
    let height = min(CGFloat(visibleHeadings.count * 9 + 9), drawerHeight * 0.85)
    miniature.frame = NSRect(x: bounds.width - width, y: (bounds.height - height) / 2, width: width, height: height)
    miniature.lineScale = CGFloat(settings.lineLength) / 100
    miniature.revealActiveLine()
  }
  private func showDrawer(animated: Bool) {
    let frame = openFrame
    let expanded = isExpanded
    let target = expanded ? frame : frame.offsetBy(dx: frame.width, dy: 0)
    if expanded && drawer.isHidden { drawer.frame = frame.offsetBy(dx: frame.width, dy: 0) }
    if expanded { drawer.isHidden = false }
    layoutDrawer(size: frame.size)
    miniature.isOpen = expanded
    miniature.setAccessibilityLabel(expanded ? "收起大纲" : "展开大纲")
    miniature.toolTip = expanded ? "收起大纲" : "展开大纲"
    if animated, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.26
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        drawer.animator().frame = target
      } completionHandler: { [weak self] in
        guard let self, !self.isExpanded else { return }
        self.drawer.isHidden = true
      }
    } else {
      drawer.frame = target
      drawer.isHidden = !expanded
    }
  }
  private func layoutDrawer(size: NSSize) {
    let headerHeight: CGFloat = 54
    let buttonSide = FormatToolButton.side
    header.frame = NSRect(x: 0, y: 0, width: size.width, height: headerHeight)
    separator.frame = header.bounds
    toggleAll.frame = NSRect(x: size.width - (14 + buttonSide), y: (headerHeight - buttonSide) / 2,
      width: buttonSide, height: buttonSide)
    scroll.frame = NSRect(x: 10, y: headerHeight + 12, width: max(0, size.width - 30),
      height: max(0, size.height - headerHeight - 26))
    table.tableColumns.first?.width = scroll.contentSize.width
    empty.frame = NSRect(x: 26, y: headerHeight + 26, width: max(0, size.width - 52), height: 50)
  }
  @objc private func togglePinned() {
    guard documentID != nil else { return }
    if isPinned { dismiss() }
    else { isPinned = true; showDrawer(animated: true) }
  }
  func dismiss(ignoreHover: Bool = true) {
    hoverWork?.cancel()
    hoverWork = nil
    isPinned = false
    isPeeking = false
    self.ignoreHover = ignoreHover
    showDrawer(animated: true)
    if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: self) {
      onDismiss?()
    }
  }

  func update(_ headings: [OutlineHeading], documentID: String?) {
    guard self.documentID != documentID || self.headings != headings else { return }
    if self.documentID != documentID {
      activePath = nil
      if documentID == nil { isPeeking = false; isPinned = false }
      scroll.contentView.scroll(to: .zero)
      miniature.resetScroll()
    }
    self.documentID = documentID
    self.headings = headings
    parents = Set(zip(headings, headings.dropFirst()).compactMap { parent, next in
      next.level > parent.level ? parent : nil
    })
    collapsed.formIntersection(parents)
    refreshRows()
    showDrawer(animated: false)
  }
  private func refreshRows() {
    let collapsed = self.collapsed
    var hiddenBelow: Int?
    visibleHeadings = headings.filter { heading in
      if let level = hiddenBelow, heading.level > level { return false }
      hiddenBelow = collapsed.contains(heading) ? heading.level : nil
      return true
    }
    miniature.headings = visibleHeadings
    miniature.activePath = activePath
    miniature.isHidden = visibleHeadings.isEmpty
    empty.isHidden = !headings.isEmpty
    toggleAll.isEnabled = !parents.isEmpty
    let label = !collapsed.isEmpty ? "全部展开" : parents.isEmpty ? "没有可折叠的标题" : "全部折叠"
    toggleAll.setGlyph(collapsed.isEmpty ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: label)
    table.reloadData()
    needsLayout = true
  }
  func highlight(_ path: [Int]?) {
    guard activePath != path else { return }
    let previous = activePath
    activePath = path
    miniature.activePath = path
    for candidate in [previous, path].compactMap({ $0 }) {
      if let index = visibleHeadings.firstIndex(where: { $0.path == candidate }),
        let row = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? OutlineRow {
        row.setActive(candidate == path)
      }
    }
  }
  func themeChanged() {
    tint.layer?.backgroundColor = NativeTheme.color("menu-bg").withAlphaComponent(CGFloat(settings.opacity) / 100).cgColor
    drawer.layer?.borderColor = NativeTheme.color("button-border").cgColor
    empty.textColor = NativeTheme.color("text-soft")
    miniature.needsDisplay = true
    table.enumerateAvailableRowViews { _, index in
      (self.table.view(atColumn: 0, row: index, makeIfNecessary: false) as? OutlineRow)?.needsDisplay = true
    }
  }
  @objc private func toggleAllBranches() {
    collapsed = collapsed.isEmpty ? parents : []
    refreshRows()
  }
  private func toggleBranch(_ heading: OutlineHeading) {
    guard parents.contains(heading) else { return }
    if collapsed.remove(heading) == nil { collapsed.insert(heading) }
    refreshRows()
  }
  func numberOfRows(in tableView: NSTableView) -> Int { visibleHeadings.count }
  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
    let identifier = NSUserInterfaceItemIdentifier("heading")
    let row = tableView.makeView(withIdentifier: identifier, owner: nil) as? OutlineRow ?? OutlineRow()
    row.identifier = identifier
    let heading = visibleHeadings[index]
    row.configure(heading, parent: parents.contains(heading), collapsed: collapsed.contains(heading), active: heading.path == activePath)
    row.onJump = { [weak self] in self?.onJump?(heading) }
    row.onToggle = { [weak self] in self?.toggleBranch(heading) }
    return row
  }
}

final class OutlineFace: NSView {
  override var isFlipped: Bool { true }
}

final class OutlineMiniature: ThemedButton {
  var headings: [OutlineHeading] = [] { didSet { revealActiveLine() } }
  var activePath: [Int]? { didSet { revealActiveLine() } }
  var lineScale: CGFloat = 1
  var isOpen = false { didSet { needsDisplay = true } }
  var onFocus: (() -> Void)?
  private var offset: CGFloat = 0
  private var limit: CGFloat { max(0, CGFloat(headings.count * 9 + 9) - bounds.height) }
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override func isAccessibilityExpanded() -> Bool { isOpen }
  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    onFocus?()
    return true
  }
  func resetScroll() { offset = 0 }
  func revealActiveLine() {
    if let index = headings.firstIndex(where: { $0.path == activePath }) {
      let y = CGFloat(index * 9 + 8)
      if y < offset || y + 2 > offset + bounds.height { offset = y - bounds.height / 2 }
    }
    offset = min(limit, max(0, offset))
    needsDisplay = true
  }
  override func scrollWheel(with event: NSEvent) {
    if isOpen || limit == 0 { super.scrollWheel(with: event); return }
    offset = min(limit, max(0, offset - event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 9)))
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    guard !isOpen else { return }
    defer { drawKeyboardFocus() }
    let normalColor = NativeTheme.color("text-muted").withAlphaComponent(0.48)
    let selectedColor = NativeTheme.color("accent-strong")
    let first = max(0, Int(offset / 9) - 1)
    let last = min(headings.count, Int((offset + bounds.height) / 9) + 1)
    guard first < last else { return }
    for index in first..<last {
      let heading = headings[index]
      let width = CGFloat(max(10, 34 - (heading.level - 1) * 5)) * lineScale
      (heading.path == activePath ? selectedColor : normalColor).setFill()
      NSBezierPath(roundedRect: NSRect(x: bounds.maxX - width - 4, y: CGFloat(index * 9 + 8) - offset,
        width: width, height: 2), xRadius: 1, yRadius: 1).fill()
    }
  }
}

final class OutlineRow: NSView {
  let titleButton = BorderlessButton()
  let disclosure = BorderlessButton()
  private var heading: OutlineHeading?
  private var isParent = false
  private var isCollapsed = false
  private var isActive = false
  private var isHovered = false
  var onJump: (() -> Void)?
  var onToggle: (() -> Void)?

  init() {
    super.init(frame: .zero)
    titleButton.target = self
    titleButton.action = #selector(jump)
    titleButton.isBordered = false
    titleButton.alignment = .left
    titleButton.lineBreakMode = .byTruncatingTail
    disclosure.target = self
    disclosure.action = #selector(toggle)
    disclosure.isBordered = false
    addSubview(titleButton)
    addSubview(disclosure)
  }
  required init?(coder: NSCoder) { fatalError() }
  func configure(_ heading: OutlineHeading, parent: Bool, collapsed: Bool, active: Bool) {
    self.heading = heading
    isParent = parent
    isCollapsed = collapsed
    isActive = active
    titleButton.toolTip = heading.title
    titleButton.setAccessibilityLabel("\(heading.level) 级标题，\(heading.title)")
    disclosure.isHidden = !parent
    disclosure.setAccessibilityLabel(collapsed ? "展开标题" : "折叠标题")
    disclosure.image = NSImage(systemSymbolName: collapsed ? "chevron.right" : "chevron.down", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
    needsLayout = true
    needsDisplay = true
  }
  func setActive(_ active: Bool) { isActive = active; needsDisplay = true }
  override func layout() {
    super.layout()
    let inset = CGFloat((heading?.level ?? 1) - 1) * 22 + 6
    disclosure.frame = NSRect(x: inset, y: 6, width: 24, height: 20)
    titleButton.frame = NSRect(x: inset + 26, y: 0, width: max(0, bounds.width - inset - 36), height: bounds.height)
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
  override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }
  override func mouseDown(with event: NSEvent) { jump() }
  override func draw(_ dirtyRect: NSRect) {
    if isActive || isHovered {
      let color = isActive ? NativeTheme.color("accent").withAlphaComponent(0.30) : NativeTheme.color("top-hover")
      color.setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 6, yRadius: 6).fill()
      if isActive {
        NativeTheme.color("accent-strong").setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 2, width: 3, height: max(0, bounds.height - 4)), xRadius: 1.5, yRadius: 1.5).fill()
      }
    }
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    let color = NativeTheme.color(isActive || heading?.level == 1 ? "text" : "text-soft")
    let title = NSAttributedString(string: heading?.title ?? "", attributes: [.font: NSFont.systemFont(ofSize: 13,
      weight: isActive || heading?.level == 1 ? .semibold : .medium), .foregroundColor: color, .paragraphStyle: paragraph])
    if titleButton.attributedTitle != title { titleButton.attributedTitle = title }
    disclosure.alphaValue = isParent && (isCollapsed || isHovered || window?.firstResponder === disclosure) ? 1 : 0.001
  }
  @objc private func jump() { onJump?() }
  @objc private func toggle() { onToggle?() }
}
