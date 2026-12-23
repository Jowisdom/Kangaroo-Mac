import AppKit

enum SidebarRailItem: String { case workspace, search, todo, attachment, pomodoro }

extension FormatToolButton {
  func drawRailControl(hovered: Bool, keyboardFocus: Bool) {
    let accent = NativeTheme.color("accent")
    let selected = state != .off
    if selected || hovered {
      accent.withAlphaComponent(selected ? 0.16 : 0.10).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }
    if let image, let context = NSGraphicsContext.current?.cgContext {
      let rect = NSRect(x: bounds.midX - image.size.width / 2, y: bounds.midY - image.size.height / 2,
        width: image.size.width, height: image.size.height)
      context.saveGState()
      context.beginTransparencyLayer(auxiliaryInfo: nil)
      image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      let tint = selected ? accent : hovered ? NativeTheme.color("text") : contentTintColor ?? NativeTheme.color("text-soft")
      tint.setFill()
      rect.fill(using: .sourceIn)
      context.endTransparencyLayer()
      context.restoreGState()
    }
    if keyboardFocus {
      let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
      ring.lineWidth = 2
      accent.setStroke()
      ring.stroke()
    }
  }
}

private final class RailInsertionMark: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class RailUtilityDivider: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    let border = NativeTheme.color("button-border")
    border.withAlphaComponent(border.alphaComponent * 0.82).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 0.5, yRadius: 0.5).fill()
  }
}

final class SidebarRail: NSStackView {
  static let detailOrderKey = "codex.rightSidebar.rail.order.v1"
  var isNavigationRail = false
  private var orderKey: String {
    isNavigationRail ? "codex.sidebar.rail.order.v1" : Self.detailOrderKey
  }
  private var defaults: [SidebarRailItem] {
    isNavigationRail ? [.workspace, .search] : [.todo, .attachment, .pomodoro]
  }
  private let mark = RailInsertionMark()
  weak var app: NativeApp?
  var buttons: [SidebarRailButton] { arrangedSubviews.compactMap { $0 as? SidebarRailButton } }

  func restoreOrder() {
    let raw = app?.todoPreferences.string(forKey: orderKey) ?? "[]"
    let items = (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [Any]) ?? []
    var order: [SidebarRailItem] = []
    for item in items {
      guard let string = item as? String,
        let panel = SidebarRailItem(
          rawValue: string.trimmingCharacters(in: .whitespacesAndNewlines)),
        defaults.contains(panel), !order.contains(panel)
      else { continue }
      order.append(panel)
    }
    order += defaults.filter { !order.contains($0) }
    let controls = buttons
    for (i, panel) in order.enumerated() {
      if let button = controls.first(where: { $0.panel == panel }), arrangedSubviews[i] !== button {
        removeArrangedSubview(button)
        insertArrangedSubview(button, at: i)
      }
    }
    placeCalendar()
  }

  private func placeCalendar() {
    guard isNavigationRail, let calendar = app?.calendarButton,
      let search = buttons.first(where: { $0.panel == .search }),
      let first = arrangedSubviews.firstIndex(of: search),
      let existing = arrangedSubviews.firstIndex(of: calendar),
      existing != first + 1
    else { return }
    removeArrangedSubview(calendar)
    if let index = arrangedSubviews.firstIndex(of: search) {
      insertArrangedSubview(calendar, at: index + 1)
    }
  }

  func move(_ source: SidebarRailButton, to target: SidebarRailButton, after: Bool) -> Bool {
    guard source !== target, buttons.contains(source), buttons.contains(target) else {
      return false
    }
    removeArrangedSubview(source)
    guard let index = arrangedSubviews.firstIndex(of: target) else { return false }
    insertArrangedSubview(source, at: index + (after ? 1 : 0))
    placeCalendar()
    if let data = try? JSONEncoder().encode(buttons.compactMap { $0.panel?.rawValue }) {
      app?.todoPreferences.set(String(decoding: data, as: UTF8.self), forKey: orderKey)
    }
    return true
  }

  func indicate(_ button: SidebarRailButton, after: Bool) {
    let box = convert(button.bounds, from: button)
    let y = isFlipped == after ? box.maxY + 2 : box.minY - 5
    if mark.superview == nil { addSubview(mark, positioned: .above, relativeTo: nil) }
    mark.frame = NSRect(x: box.minX + 6, y: y, width: max(1, box.width - 12), height: 3)
    mark.wantsLayer = true
    mark.layer?.cornerRadius = 1.5
    let accent = NativeTheme.color("accent")
    mark.layer?.backgroundColor = accent.blended(withFraction: 0.24, of: .white)?.cgColor
    mark.layer?.shadowColor = accent.cgColor
    mark.layer?.shadowOpacity = 0.24
    mark.layer?.shadowRadius = 1
    mark.layer?.shadowOffset = .zero
  }
  func clearMark() { mark.removeFromSuperview() }
}

final class SidebarRailButton: FormatToolButton, NSDraggingSource {
  private static let type = NSPasteboard.PasteboardType("com.wisdom.kangaroo.native-detail-rail")
  var panel: SidebarRailItem?
  weak var rail: SidebarRail?
  func enableDrag(_ panel: SidebarRailItem, in rail: SidebarRail) {
    isSidebarRailControl = true
    self.panel = panel
    self.rail = rail
    registerForDraggedTypes([Self.type])
  }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
  override func mouseDown(with event: NSEvent) {
    guard let window, let panel else {
      super.mouseDown(with: event)
      return
    }
    focusRailFromMouse()
    let origin = event.locationInWindow
    highlight(true)
    while let next = window.nextLeftDragEvent() {
      let point = convert(next.locationInWindow, from: nil)
      if next.type == .leftMouseUp {
        highlight(false)
        if bounds.contains(point) { _ = sendAction(action, to: target) }
        return
      }
      guard hypot(next.locationInWindow.x - origin.x, next.locationInWindow.y - origin.y) >= 4
      else { continue }
      highlight(false)
      let writer = NSPasteboardItem()
      writer.setString(panel.rawValue, forType: Self.type)
      let item = NSDraggingItem(pasteboardWriter: writer)
      let image = NSImage(size: bounds.size)
      if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
        cacheDisplay(in: bounds, to: bitmap)
        image.addRepresentation(bitmap)
      }
      item.setDraggingFrame(bounds, contents: image)
      setDragging(true)
      let session = beginDraggingSession(with: [item], event: next, source: self)
      session.animatesToStartingPositionsOnCancelOrFail = false
      return
    }
    highlight(false)
  }
  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    context == .withinApplication ? .move : []
  }
  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
  ) {
    setDragging(false)
    rail?.clearMark()
  }
  private func setDragging(_ dragging: Bool) {
    wantsLayer = true
    alphaValue = dragging ? 0.55 : 1
    layer?.setAffineTransform(dragging ? CGAffineTransform(scaleX: 0.985, y: 0.985) : .identity)
  }

  private func validSource(_ sender: NSDraggingInfo) -> SidebarRailButton? {
    guard let source = sender.draggingSource as? SidebarRailButton,
      source !== self, window != nil, source.window === window
    else { return nil }
    return source
  }
  private func isAfter(_ sender: NSDraggingInfo) -> Bool {
    let y = convert(sender.draggingLocation, from: nil).y
    return isFlipped ? y > bounds.midY : y < bounds.midY
  }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard let source = validSource(sender) else { return [] }
    source.setDragging(false)
    rail?.indicate(self, after: isAfter(sender))
    return .move
  }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    draggingEntered(sender)
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { rail?.clearMark() }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    defer { rail?.clearMark() }
    guard let source = validSource(sender) else { return false }
    return rail?.move(source, to: self, after: isAfter(sender)) == true
  }
}
