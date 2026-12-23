import AppKit

extension NSWindow {
  /// A system gesture or window change can consume mouse-up. A timed wait
  /// checks for cancellation without ending an intentional stationary hold.
  /// Never synthesize a click for a release we did not receive.
  func nextLeftDragEvent(whilePressed: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }) -> NSEvent? {
    repeat {
      if let event = nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
        until: Date(timeIntervalSinceNow: 0.1), inMode: .eventTracking, dequeue: true) {
        return event
      }
    } while isVisible && !isMiniaturized && whilePressed()
    return nil
  }
}

/// Thin theme-aware dividers separate panes without occupying layout space.
final class ChromeSeparator: NSView {
  enum Edge { case bottom, leading, top }
  let edge: Edge
  init(_ edge: Edge) {
    self.edge = edge
    super.init(frame: .zero)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    let pixel = 1 / (window?.backingScaleFactor ?? 1)
    let line: NSRect
    switch edge {
    case .bottom: line = NSRect(x: 0, y: 0, width: bounds.width, height: pixel)
    case .leading: line = NSRect(x: 0, y: 0, width: pixel, height: bounds.height)
    case .top: line = NSRect(x: 0, y: bounds.maxY - pixel, width: bounds.width, height: pixel)
    }
    NativeTheme.color("top-border").setFill()
    line.fill()
  }
}

extension NSView {
  func addChromeSeparator(_ edge: ChromeSeparator.Edge) {
    let line = ChromeSeparator(edge)
    line.translatesAutoresizingMaskIntoConstraints = false
    addSubview(line, positioned: .above, relativeTo: nil)
    NSLayoutConstraint.activate([
      line.leadingAnchor.constraint(equalTo: leadingAnchor),
      line.trailingAnchor.constraint(equalTo: trailingAnchor),
      line.topAnchor.constraint(equalTo: topAnchor),
      line.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }
}

final class EditorCanvasView: NSView {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var isFlipped: Bool { true }
  var onBlankClick: ((NSPoint) -> Void)?
  var onClipboardMenu: (() -> NSMenu?)?
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    // Gaps between rows belong to the same blank canvas as the page margins.
    if hit is ParagraphPage || (hit is NSStackView && hit?.superview is EditorPage) { return self }
    return hit
  }
  override func menu(for event: NSEvent) -> NSMenu? { onClipboardMenu?() ?? super.menu(for: event) }
  override func mouseDown(with event: NSEvent) {
    onBlankClick?(convert(event.locationInWindow, from: nil))
  }
}

/// Lay out the window chrome within the space provided by the window.
final class WindowLayoutHost: NSView {
  let content: NSView
  private let topInset: CGFloat
  private let bottomInset: CGFloat

  init(_ content: NSView, topInset: CGFloat = 0, bottomInset: CGFloat = 0) {
    self.content = content
    self.topInset = topInset
    self.bottomInset = bottomInset
    super.init(frame: .zero)
    addSubview(content)
  }

  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    fitContent()
  }
  func fitContent() {
    let frame = NSRect(x: bounds.minX, y: bounds.minY + (isFlipped ? topInset : bottomInset),
      width: bounds.width, height: max(0, bounds.height - topInset - bottomInset))
    if content.frame != frame { content.frame = frame }
  }
}

final class DocumentSplitView: NSSplitView, NSSplitViewDelegate {
  private weak var workspaceHost: WindowLayoutHost?
  weak var findBar: DocumentFindBar?
  func showWorkspace(_ content: NSView) {
    let host = WindowLayoutHost(content, topInset: 2, bottomInset: 1)
    workspaceHost = host
    insertArrangedSubview(host, at: 0)
    updateRailEnd()
  }
  func hideWorkspace() {
    workspaceHost?.content.removeFromSuperview()
    workspaceHost?.removeFromSuperview()
    workspaceHost = nil
    updateRailEnd()
  }
  var detailPercent: CGFloat = 24 { didSet { updateRailEnd() } }
  var onDetailResize: (() -> Void)?
  private var sidebarTracking: NSTrackingArea?
  private var workspaceToolTip: NSView.ToolTipTag?
  private var hoveringWorkspace = false, trackingWorkspace = false
  private var dividerTracking: NSTrackingArea?
  private var hoveringDetail = false, trackingDetail = false
  var workspacePercent: CGFloat = 22 { didSet { updateRailEnd() } }
  var onWorkspaceResize: (() -> Void)?
  private weak var detailHost: WindowLayoutHost?
  var attachmentPane: NSView? { detailHost?.content }
  func replaceDetailPane(with content: NSView?) {
    defer { updateRailEnd() }
    detailHost?.content.removeFromSuperview()
    detailHost?.removeFromSuperview()
    detailHost = nil
    guard let content else { return }
    let host = WindowLayoutHost(content, topInset: 2, bottomInset: 1)
    detailHost = host
    addArrangedSubview(host)
  }
  weak var detailTrailingConstraint: NSLayoutConstraint?
  func updateRailEnd(layoutNow: Bool = true) {
    guard let trailing = detailTrailingConstraint, let root = window?.contentView else { return }
    // Keep both rails reachable even if the two saved percentages add up to more than 100%.
    let end: CGFloat = detailHost == nil ? 0 : -1
    guard trailing.constant != end else { return }
    trailing.constant = end
    if layoutNow && window?.isVisible == true { root.layoutSubtreeIfNeeded() }
  }

  // Preferences are ratios including a rail. Reserve enough actual panel space
  // for the header actions and the clock, without rewriting the saved ratios.
  private let minimumEditorWidth: CGFloat = 280
  private func widthRange(for pane: NSView) -> ClosedRange<CGFloat> {
    let width = window?.contentView?.bounds.width ?? bounds.width
    if pane === workspaceHost {
      let minimum = max(148, width * 0.10 - 38)
      return minimum...max(minimum, width * 0.60 - 38)
    }
    if pane === detailHost {
      let minimum = max(236, width * 0.10 - 38)
      return minimum...max(minimum, width * 0.50 - 38)
    }
    return minimumEditorWidth...CGFloat.greatestFiniteMagnitude
  }

  func layoutPanes() {
    let panes = arrangedSubviews
    guard !panes.isEmpty else { return }
    let availableWidth = max(0, bounds.width - CGFloat(panes.count - 1) * dividerThickness)
    let left = panes.first { $0 === workspaceHost }
    let right = panes.first { $0 === detailHost }
    let width = window?.contentView?.bounds.width ?? bounds.width
    let leftMin = left.map { widthRange(for: $0).lowerBound } ?? 0
    let rightMin = right.map { widthRange(for: $0).lowerBound } ?? 0
    let leftExtra = left == nil ? 0 : max(0, width * min(workspacePercent, 60) / 100 - 38 - leftMin)
    let rightExtra = right == nil ? 0 : max(0, width * min(detailPercent, 50) / 100 - 38 - rightMin)
    let room = max(0, availableWidth - minimumEditorWidth - leftMin - rightMin)
    let extra = leftExtra + rightExtra
    let scale = extra > room ? room / extra : 1
    let leftWidth = min(availableWidth, leftMin + leftExtra * scale)
    let rightWidth = min(availableWidth - leftWidth, rightMin + rightExtra * scale)
    let editorWidth = max(0, availableWidth - leftWidth - rightWidth)
    findBar?.setEditorWidth(editorWidth)

    var x = bounds.minX
    for pane in panes {
      let width = pane === left ? leftWidth : pane === right ? rightWidth : editorWidth
      pane.frame = NSRect(x: x, y: bounds.minY, width: width, height: bounds.height)
      if let host = pane as? WindowLayoutHost {
        host.fitContent()
        host.content.layoutSubtreeIfNeeded()
      }
      x += width + dividerThickness
    }
    updateWorkspaceTracking()
    updateDetailTracking()
  }

  private var detailDividerRect: NSRect {
    guard let pane = detailHost, pane.superview === self else { return .zero }
    return NSRect(x: pane.frame.minX - 7, y: bounds.minY + (isFlipped ? 2 : 0),
      width: 12, height: max(0, bounds.height - 2))
  }
  private var workspaceDividerVisualRect: NSRect {
    guard let pane = workspaceHost, pane.superview === self else { return .zero }
    let x = pane.frame.maxX + dividerThickness - 6
    return NSRect(x: x, y: bounds.minY + (isFlipped ? 2 : 0),
      width: 12, height: max(0, bounds.height - 2))
  }
  private var workspaceDividerRect: NSRect {
    var rect = workspaceDividerVisualRect
    if detailHost != nil { rect.size.width = min(rect.width, max(0, detailDividerRect.minX - rect.minX)) }
    return rect
  }
  private func isWorkspaceDivider(_ point: NSPoint) -> Bool { workspaceDividerRect.contains(point) }

  private func updateWorkspaceTracking() {
    let rect = workspaceDividerRect
    guard sidebarTracking?.rect != rect, !(rect.isEmpty && sidebarTracking == nil) else { return }
    if let tag = workspaceToolTip { removeToolTip(tag); workspaceToolTip = nil }
    if let area = sidebarTracking { removeTrackingArea(area); setNeedsDisplay(NSRect(x: area.rect.minX, y: area.rect.minY, width: 12, height: area.rect.height)); sidebarTracking = nil }
    hoveringWorkspace = false
    if !rect.isEmpty {
      let area = NSTrackingArea(rect: rect, options: [.activeInKeyWindow, .mouseEnteredAndExited], owner: self, userInfo: nil)
      addTrackingArea(area)
      sidebarTracking = area
      workspaceToolTip = addToolTip(rect, owner: "拖拽调整侧边栏宽度" as NSString, userData: nil)
      setNeedsDisplay(workspaceDividerVisualRect)
    }
    window?.invalidateCursorRects(for: self)
  }
  func resizeWorkspace(atWindowX x: CGFloat) {
    guard let width = window?.contentView?.bounds.width, width > 0 else { return }
    workspacePercent = (min(60, max(10, x * 100 / width)) * 10).rounded() / 10
    layoutPanes()
  }
  private func isDetailDivider(_ point: NSPoint) -> Bool { detailDividerRect.contains(point) }
  private func updateDetailTracking() {
    let rect = detailDividerRect
    if dividerTracking?.rect == rect || (rect.isEmpty && dividerTracking == nil) { return }
    if let area = dividerTracking { removeTrackingArea(area); dividerTracking = nil; setNeedsDisplay(area.rect) }
    hoveringDetail = false
    if !rect.isEmpty {
      let area = NSTrackingArea(rect:rect,options:[.activeInKeyWindow,.mouseEnteredAndExited],owner:self,userInfo:nil)
      addTrackingArea(area); dividerTracking = area
      setNeedsDisplay(rect)
    }
    window?.invalidateCursorRects(for:self)
  }
  override func resetCursorRects() {
    super.resetCursorRects()
    if !workspaceDividerRect.isEmpty { addCursorRect(workspaceDividerRect, cursor: .resizeLeftRight) }
    if !detailDividerRect.isEmpty { addCursorRect(detailDividerRect,cursor:.resizeLeftRight) }
  }
  override func mouseEntered(with event: NSEvent) {
    if event.trackingArea === sidebarTracking { hoveringWorkspace = true; setNeedsDisplay(workspaceDividerVisualRect); return }
    guard event.trackingArea === dividerTracking else { super.mouseEntered(with:event); return }
    hoveringDetail = true; setNeedsDisplay(detailDividerRect)
  }
  override func mouseExited(with event: NSEvent) {
    if event.trackingArea === sidebarTracking { hoveringWorkspace = false; setNeedsDisplay(workspaceDividerVisualRect); return }
    guard event.trackingArea === dividerTracking else { super.mouseExited(with:event); return }
    hoveringDetail = false; setNeedsDisplay(detailDividerRect)
  }
  override func drawDivider(in rect: NSRect) {
    let center = NSPoint(x: rect.midX, y: rect.midY)
    let left = workspaceHost.map { abs($0.frame.maxX - rect.minX) < 0.01 } ?? false
    guard left || isDetailDivider(center) else { super.drawDivider(in: rect); return }
    let handle = left ? workspaceDividerVisualRect : detailDividerRect
    let highlighted = left ? trackingWorkspace || hoveringWorkspace : trackingDetail || hoveringDetail
    let border = NativeTheme.color("button-border")
    let color = highlighted ? (NativeTheme.color("accent").blended(withFraction: 0.4, of: border) ?? border)
      : border.withAlphaComponent(border.alphaComponent * 0.82 * 0.85)
    color.setFill()
    NSRect(x: rect.midX - 0.5, y: handle.minY, width: 1, height: handle.height).intersection(rect).fill()
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point,from:superview)
    if bounds.contains(local), isWorkspaceDivider(local) { return self }
    return bounds.contains(local) && isDetailDivider(local) ? self : super.hitTest(point)
  }
  func resizeDetail(atWindowX x: CGFloat) {
    guard let width = window?.contentView?.bounds.width, width > 0 else { return }
    let rightEdge = detailHost == nil ? width : convert(bounds, to: nil).maxX + 37
    detailPercent = (min(50,max(10,100*(rightEdge-x)/width))*10).rounded()/10
    layoutPanes()
  }
  override func mouseDown(with event: NSEvent) {
    if isWorkspaceDivider(convert(event.locationInWindow, from: nil)), let window {
      trackingWorkspace = true
      defer { trackingWorkspace = false; setNeedsDisplay(workspaceDividerVisualRect) }
      resizeWorkspace(atWindowX: event.locationInWindow.x)
      while let next = window.nextLeftDragEvent() {
        if next.type == .leftMouseUp { break }
        resizeWorkspace(atWindowX: next.locationInWindow.x)
      }
      onWorkspaceResize?()
      return
    }
    guard isDetailDivider(convert(event.locationInWindow,from:nil)), let window else {
      super.mouseDown(with:event); return
    }
    trackingDetail = true
    defer { trackingDetail = false; setNeedsDisplay(detailDividerRect) }
    resizeDetail(atWindowX:event.locationInWindow.x)
    while let next = window.nextLeftDragEvent() {
      if next.type == .leftMouseUp { break }
      resizeDetail(atWindowX:next.locationInWindow.x)
    }
    onDetailResize?()
  }
  override func setPosition(_ position: CGFloat, ofDividerAt index: Int) {
    if arrangedSubviews.indices.contains(index), arrangedSubviews[index] === workspaceHost {
      resizeWorkspace(atWindowX: convert(.init(x: position, y: 0), to: nil).x)
      onWorkspaceResize?()
      return
    }
    if arrangedSubviews.indices.contains(index+1), arrangedSubviews[index+1] === detailHost,
      let width = window?.contentView?.bounds.width, width > 0 {
      let requested = bounds.maxX - position - dividerThickness + 38
      detailPercent = (min(50,max(10,requested*100/width))*10).rounded()/10
      layoutPanes()
      onDetailResize?()
    } else { super.setPosition(position,ofDividerAt:index) }
  }

  func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
    updateRailEnd(layoutNow: false)
    layoutPanes()
  }

  func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimum: CGFloat,
    ofSubviewAt dividerIndex: Int) -> CGFloat {
    let leading = arrangedSubviews[dividerIndex]
    let trailing = arrangedSubviews[dividerIndex + 1]
    return max(proposedMinimum, leading.frame.minX + widthRange(for: leading).lowerBound,
      trailing.frame.maxX - dividerThickness - widthRange(for: trailing).upperBound)
  }

  func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximum: CGFloat,
    ofSubviewAt dividerIndex: Int) -> CGFloat {
    let leading = arrangedSubviews[dividerIndex]
    let trailing = arrangedSubviews[dividerIndex + 1]
    return min(proposedMaximum, leading.frame.minX + widthRange(for: leading).upperBound,
      trailing.frame.maxX - dividerThickness - widthRange(for: trailing).lowerBound)
  }

  func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
    forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
    if arrangedSubviews.indices.contains(dividerIndex), arrangedSubviews[dividerIndex] === workspaceHost { return workspaceDividerRect }
    if arrangedSubviews.indices.contains(dividerIndex + 1), arrangedSubviews[dividerIndex + 1] === detailHost {
      return detailDividerRect
    }
    return drawnRect.insetBy(dx: -4, dy: 0)
  }
}

class SidebarRowButton: NSButton {
  var rowIndent: CGFloat = 0
  private var hovered = false
  var rowTextColor: NSColor { NativeTheme.color(state == .on && NativeTheme.current.isDark ? "top-text" : "text") }
  var rowSymbolColor: NSColor {
    if state == .on { return NativeTheme.color(NativeTheme.current.isDark ? "top-text" : "accent-strong") }
    return contentTintColor ?? NativeTheme.color("text-soft")
  }
  // Sidebar rows truncate to the pane width. A long filename must never resize the pane.
  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: 28)
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: bounds,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
  override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
  override func becomeFirstResponder() -> Bool {
    needsDisplay = true
    return super.becomeFirstResponder()
  }
  override func resignFirstResponder() -> Bool {
    needsDisplay = true
    return super.resignFirstResponder()
  }
  override func draw(_ dirtyRect: NSRect) {
    let rect = bounds.insetBy(dx: 1, dy: 1)
    if state == .on && NativeTheme.current.isDark && self is WorkspaceTreeButton {
      NativeTheme.drawActiveTab(in: rect, flipped: isFlipped)
    } else if hovered || state == .on {
      let shape = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
      let selected = hovered ? "native-row-active-hover" : "native-row-active"
      NativeTheme.color(state == .on ? selected : "top-hover").setFill()
      shape.fill()
      if state == .on && !NativeTheme.current.isDark {
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NativeTheme.color("accent-strong").setFill()
        NSRect(x: rect.minX, y: rect.minY, width: 3, height: rect.height).fill()
        NSGraphicsContext.restoreGraphicsState()
      }
    }
    if window?.firstResponder === self {
      NativeTheme.color("accent").setStroke()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 5, yRadius: 5).stroke()
    }
    if let image {
      let symbol = image.withSymbolConfiguration(.init(hierarchicalColor: rowSymbolColor)) ?? image
      symbol.draw(in: NSRect(x: rowIndent + 7, y: bounds.midY - 6.5, width: 13, height: 13))
    }
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingMiddle
    let rowFont = font ?? .systemFont(ofSize: 13)
    let x = rowIndent + (image == nil ? 7 : 27)
    let height = ceil(rowFont.ascender - rowFont.descender + rowFont.leading)
    (title as NSString).draw(in: NSRect(x: x, y: floor(bounds.midY - height / 2),
      width: max(0, bounds.width - x - 6), height: height + 2), withAttributes: [
      .font: rowFont, .foregroundColor: rowTextColor,
      .paragraphStyle: paragraph,
    ])
  }
}

extension NativeApp {
  func buildDocumentBar() -> NSStackView {
    let bar = stack(.horizontal)
    bar.alignment = .centerY
    bar.spacing = 3
    // The first 78 points belong to the standard macOS window buttons.
    bar.edgeInsets = NSEdgeInsets(top: 0, left: 78, bottom: 0, right: 8)
    themeSurface(bar, "top-tabs-bg")
    bar.addArrangedSubview(tabScroll)
    tabScroll.heightAnchor.constraint(equalToConstant: ThemeTabButton.height).isActive = true
    tabViewportWidth = tabScroll.widthAnchor.constraint(equalToConstant: 0)
    tabViewportWidth.priority = .defaultHigh
    tabViewportWidth.isActive = true
    let addTab = chromeButton("新建标签页 (⌘N)", symbol: "plus", action: #selector(newDocument))
    newTabButton = addTab
    addTab.identifier = .init("new-tab")
    addTab.setAccessibilityLabel(NativeLanguage.text("新建标签页"))
    bar.addArrangedSubview(addTab)
    let spacer = NSView()
    bar.addArrangedSubview(spacer)
    spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true

    bar.addChromeSeparator(.bottom)
    return bar
  }

  func updatePaneButtons() {
    func update(_ button: FormatToolButton?, title: String, shown: Bool) {
      button?.state = shown ? .on : .off
      let label = NativeLanguage.text((shown ? "隐藏" : "显示") + title)
      button?.toolTip = label
      button?.setAccessibilityLabel(label)
      button?.needsDisplay = true
    }
    updateNavigationButtons()
    update(attachmentPaneButton, title: "附件", shown: attachmentPane.superview != nil)
    update(todoPaneButton, title: "待办", shown: todoPane.superview != nil)
    update(pomodoroPaneButton, title: "番茄钟", shown: visibleDetailPanel == .pomodoro)
    let open = visibleDetailPanel != nil
    detailToggleButton?.image = NavigationArtwork.images[open ? "expand" : "collapse"]
    detailToggleButton?.state = open ? .off : .on
    let label = NativeLanguage.text((open ? "隐藏" : "显示") + "详情侧边栏")
    detailToggleButton?.toolTip = label
    detailToggleButton?.setAccessibilityLabel(label)
  }

  @objc func toggleWorkspacePane() {
    if writingFocus != nil {
      endWritingFocus()
      if navigationExpanded { return }
    }
    let expanded = !navigationExpanded
    if calendarWorkspace != nil {
      calendarNavigationExpanded = expanded
    } else if expanded {
      showWorkspacePane()
    } else {
      endWorkspaceInlineRename()
      documentSplit.hideWorkspace()
      documentSplit.layoutPanes()
    }
    saveNavigationVisibility(expanded)
    window.makeFirstResponder(navigationCollapseButton)
  }

  func showWorkspacePane() {
    endWritingFocus()
    guard workspacePane.superview == nil else { return }
    workspacePane.setFrameSize(NSSize(width: workspacePaneWidth, height: documentSplit.bounds.height))
    documentSplit.showWorkspace(workspacePane)
    documentSplit.layoutPanes()
    updatePaneButtons()
    paintTheme()
  }

  @objc func toggleAttachmentPane() {
    toggleDetailPanel(todo: false)
  }

  @objc func toggleFormatPane() {
    if writingFocus != nil {
      endWritingFocus()
      if formatScroll?.isHidden == false { return }
    }
    guard let formatScroll else { return }
    formatPopover?.close()
    formatScroll.isHidden.toggle()
    formatWidth.constant = current == nil || formatScroll.isHidden ? 0 : 36
    documentFind.setEditorWidth(editorScroll.superview?.bounds.width ?? 0)
    sidebarLayoutDefaults?.set(formatScroll.isHidden ? "hidden" : "visible", forKey: "codex.toolbar.visibility.v1")
    formatVisibilityChanged = true
    updatePaneButtons()
  }

  func updateDocumentStatus(_ message: String, visible: Bool = true) {
    let shouldAnnounce = visible && status.stringValue != message && current?.automaticSaveError != nil
    status.stringValue = message
    if shouldAnnounce {
      NSAccessibility.post(element: status, notification: .announcementRequested, userInfo: [
        .announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
    }
    status.toolTip = message.isEmpty ? nil : message
    status.superview?.isHidden = !visible
    statusHeight.constant = visible ? 22 : 0
  }

  func chromeButton(_ label: String, symbol: String, action: Selector,
    side: CGFloat = FormatToolButton.side, rail: (SidebarRailItem, SidebarRail)? = nil
  ) -> FormatToolButton {
    let control: FormatToolButton
    if let (panel, stack) = rail {
      let item = SidebarRailButton(title: "", target: self, action: action)
      item.enableDrag(panel,in:stack)
      control = item
    } else { control = FormatToolButton(title: "", target: self, action: action) }
    control.setGlyph(symbol, label: label)
    control.imagePosition = .imageOnly
    control.isBordered = false
    control.setToolbarSize(side)
    return control
  }

  func sidebarHeading(_ title: String) -> NSTextField {
    let label = NSTextField(labelWithString: NativeLanguage.text(title))
    label.font = .systemFont(ofSize: 13, weight: .semibold)
    label.lineBreakMode = .byTruncatingTail
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
  }

  func sidebarEmptyLabel(_ title: String) -> NSTextField {
    let label = NSTextField(labelWithString: NativeLanguage.text(title))
    label.identifier = .init("theme-muted")
    label.font = .systemFont(ofSize: 12)
    return label
  }

  func addSidebarRow(_ row: SidebarRowButton, symbol: String, depth: Int = 0,
    height: CGFloat = 28, in list: NSStackView
  ) {
    row.rowIndent = CGFloat(depth) * 12
    row.isBordered = false
    // The row draws its own focus outline across the full width.
    row.focusRingType = .none
    row.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    row.font = typography.ui(13)
    row.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    row.setAccessibilityLabel(row.title)
    list.addArrangedSubview(row)
    row.widthAnchor.constraint(equalTo: list.widthAnchor,
      constant: -list.edgeInsets.left - list.edgeInsets.right).isActive = true
    row.heightAnchor.constraint(equalToConstant: height).isActive = true
  }

  func showEditorWelcome() {
    guard let canvas = editorScroll.documentView else { return }
    let welcome = EditorWelcome(self)
    welcome.translatesAutoresizingMaskIntoConstraints = false
    canvas.addSubview(welcome)
    NSLayoutConstraint.activate([
      welcome.topAnchor.constraint(equalTo: canvas.topAnchor),
      welcome.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
      welcome.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
      welcome.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
      welcome.heightAnchor.constraint(greaterThanOrEqualToConstant: 390)
    ])
    editorScroll.contentView.scroll(to: .zero)
    editorWelcome = welcome
  }
}
