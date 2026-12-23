import AppKit
import KangarooCore

func hasDroppableAssets(_ pasteboard: NSPasteboard) -> Bool {
  pasteboard.availableType(from: DroppedFile.editorTypes) != nil
}

private final class AssetInsertionIndicator: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    NativeTheme.color("accent").setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 1.5, yRadius: 1.5).fill()
  }
}

final class AssetDropScrollView: NSScrollView {
  var onViewportTiled: (() -> Void)?
  var acceptsAssets: (() -> Bool)?
  var onAssetHover: ((NSPasteboard, NSPoint) -> NSRect?)?
  var onAssetDrop: ((NSPasteboard, NSPoint) -> Bool)?
  private let indicator = AssetInsertionIndicator()
  var insertionIndicatorVisible: Bool { indicator.superview != nil && !indicator.isHidden }

  var viewportTrailingInset: CGFloat {
    let gutter = max(0, bounds.maxX - contentView.frame.maxX)
    guard hasVerticalScroller, let scroller = verticalScroller else { return gutter }
    if scroller.frame.width > 0 {
      return scroller.frame.midX < bounds.midX ? gutter : max(gutter, bounds.maxX - scroller.frame.minX)
    }
    return max(gutter, NSScroller.scrollerWidth(for: scroller.controlSize, scrollerStyle: scrollerStyle))
  }

  override func tile() {
    super.tile()
    if scrollerStyle == .legacy, let scroller = verticalScroller, !scroller.isHidden,
      scroller.frame.minX > 0 && scroller.frame.width > 0 {
      // v3's thin scrolling track reserves 11 points only while the document overflows.
      let end = scroller.frame.maxX
      var track = scroller.frame
      track.origin.x = max(contentView.frame.minX, end - 11)
      track.size.width = end - track.minX
      var viewport = contentView.frame
      viewport.size.width = max(0, track.minX - viewport.minX)
      if track != scroller.frame { scroller.frame = track }
      if viewport != contentView.frame { contentView.frame = viewport }
    }
    onViewportTiled?()
  }

  func showInsertionIndicator(_ windowRect: NSRect?) {
    guard let windowRect else {
      indicator.isHidden = true
      return
    }
    let viewport = contentView.convert(contentView.bounds, to: self)
    let frame = convert(windowRect, from: nil).intersection(viewport)
    guard !frame.isEmpty else { indicator.isHidden = true; return }
    if indicator.superview == nil {
      indicator.translatesAutoresizingMaskIntoConstraints = false
      addSubview(indicator, positioned: .above, relativeTo: nil)
    }
    indicator.frame = frame
    indicator.isHidden = false
    indicator.needsDisplay = true
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    draggingUpdated(sender)
  }
  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    updateAssetDrag(sender.draggingPasteboard, at: sender.draggingLocation)
  }
  func updateAssetDrag(_ pasteboard: NSPasteboard, at point: NSPoint) -> NSDragOperation {
    guard acceptsAssets?() == true, hasDroppableAssets(pasteboard),
      let rect = onAssetHover?(pasteboard, point) else {
      showInsertionIndicator(nil)
      return []
    }
    showInsertionIndicator(rect)
    return pasteboard.availableType(from: [NativeMediaCard.moveType]) != nil ? .move : .copy
  }
  override func draggingExited(_ sender: (any NSDraggingInfo)?) { showInsertionIndicator(nil) }
  override func draggingEnded(_ sender: any NSDraggingInfo) { showInsertionIndicator(nil) }
  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    !draggingUpdated(sender).isEmpty
  }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    showInsertionIndicator(nil)
    guard acceptsAssets?() == true, hasDroppableAssets(sender.draggingPasteboard) else { return false }
    return onAssetDrop?(sender.draggingPasteboard, sender.draggingLocation) ?? false
  }
}

struct AssetDropLocation {
  let position: Int
  let indicator: NSRect
  var textFrame: NSRect?
}

extension NativeApp {
  private func movingCard(_ pasteboard: NSPasteboard) -> NativeMediaCard? {
    guard let token = pasteboard.string(forType: NativeMediaCard.moveType),
      let card = mediaViews.first(where: { $0.moveToken == token && $0.editable && $0.path == selectedMediaPath }),
      current?.document.node(at: card.path) == card.node else { return nil }
    return card
  }

  func assetDropLocation(at windowPoint: NSPoint, pasteboard: NSPasteboard? = nil) -> AssetDropLocation? {
    guard let location = nearestAssetLocation(at: windowPoint) else { return nil }
    guard let pasteboard, pasteboard.availableType(from: [NativeMediaCard.moveType]) != nil else { return location }
    guard let card = movingCard(pasteboard), let session = current,
      let target = try? MediaEditing.dropPosition(in: session.document, node: card.node, at: location.position),
      let source = mediaRange(card.path), target < source.from || target > source.to else { return nil }
    if target == location.position { return location }
    let after = target > location.position
    let frame = location.textFrame ?? location.indicator
    return blockDropLocation(frame, after: after, position: target)
  }

  private func nearestAssetLocation(at windowPoint: NSPoint) -> AssetDropLocation? {
    guard let session = current, session.store.warning == nil,
      editorScroll.contentView.convert(editorScroll.contentView.bounds, to: nil).contains(windowPoint)
    else { return nil }

    func distance(_ view: NSView) -> CGFloat {
      let rect = view.convert(view.bounds, to: nil)
      let dx = max(rect.minX - windowPoint.x, windowPoint.x - rect.maxX, 0)
      let dy = max(rect.minY - windowPoint.y, windowPoint.y - rect.maxY, 0)
      return dx * dx + dy * dy
    }
    let nearestText = textViews.min { distance($0) < distance($1) }
    let nearestCard = mediaViews.min { distance($0) < distance($1) }
    if let card = nearestCard, nearestText.map({ distance(card) < distance($0) }) ?? true,
      let range = mediaRange(card.path) {
      let rect = card.convert(card.bounds, to: nil)
      let after = windowPoint.y < rect.midY
      return blockDropLocation(rect, after: after, position: after ? range.to : range.from)
    }
    guard let text = nearestText,
      let start = try? DocumentModel.position(in: session.document, path: text.nodePath, offset: 0)
    else { return nil }
    let rect = text.convert(text.bounds, to: nil)
    let block = session.document.node(at: text.nodePath)
    let end = DocumentModel.contentSize(block)
    if block.type == "codeBlock" {
      // A media block cannot be inserted into literal source code.
      let container: NSView = (text.enclosingScrollView as NSView?) ?? text
      let frame = container.convert(container.bounds, to: nil)
      let after = windowPoint.y < frame.midY
      return blockDropLocation(frame, after: after, position: after ? start + end + 1 : start - 1)
    }
    let point = text.convert(windowPoint, from: nil)
    let offset = windowPoint.y > rect.maxY ? 0 : windowPoint.y < rect.minY ? end
      : min(end, text.characterIndexForInsertion(at: point))
    var location = assetTextLocation(text, offset: offset, start: start, length: end)
    location.textFrame = rect
    return location
  }

  private func blockDropLocation(_ frame: NSRect, after: Bool, position: Int) -> AssetDropLocation {
    AssetDropLocation(position: position, indicator: NSRect(x: frame.minX, y: (after ? frame.minY : frame.maxY) - 1,
      width: frame.width, height: 3))
  }

  private func assetTextLocation(_ text: BlockTextView, offset: Int, start: Int, length: Int) -> AssetDropLocation {
    guard offset > 0, offset < length, let insertion = text.insertionRect(at: offset) else {
      return blockDropLocation(text.convert(text.bounds, to: nil), after: offset > 0, position: start + offset)
    }
    let caret = text.convert(insertion, to: nil)
    return AssetDropLocation(position: start + offset,
      indicator: NSRect(x: caret.minX - 1, y: caret.minY, width: 3, height: caret.height))
  }

  func previewAssetPickerInsertion() -> Int? {
    guard let session = current else { return nil }
    let position = activeDocumentRange()?.to ?? DocumentModel.contentSize(session.document)
    if let card = mediaViews.first(where: { $0.path == selectedMediaPath || mediaRange($0.path)?.to == position }) {
      editorScroll.showInsertionIndicator(blockDropLocation(card.convert(card.bounds, to: nil),
        after: true, position: position).indicator)
      return position
    }
    let entries = DocumentModel.textBlocks(in: session.document)
    guard let entry = entries.first(where: {
        $0.start <= position && position <= $0.start + $0.length
      }) ?? entries.last, let text = textViews.first(where: { $0.nodePath == entry.path }) else { return position }
    if entry.node.type == "codeBlock" {
      let container: NSView = (text.enclosingScrollView as NSView?) ?? text
      let after = entry.start + entry.length + 1
      editorScroll.showInsertionIndicator(blockDropLocation(container.convert(container.bounds, to: nil),
        after: true, position: after).indicator)
      return after
    }
    let offset = min(entry.length, max(0, position - entry.start))
    let location = assetTextLocation(text, offset: offset, start: entry.start, length: entry.length)
    editorScroll.showInsertionIndicator(location.indicator)
    return position
  }

  func dropAssets(_ pasteboard: NSPasteboard, at windowPoint: NSPoint) -> Bool {
    focused?.unmarkText()
    guard let location = assetDropLocation(at: windowPoint, pasteboard: pasteboard) else { return false }
    if pasteboard.availableType(from: [NativeMediaCard.moveType]) != nil {
      guard let card = movingCard(pasteboard), let session = current,
        let edit = try? MediaEditing.move(session.document, path: card.path, to: location.position)
      else { return false }
      let selection = EditorSelection(path: edit.path, range: .init(location: 0, length: 0), mediaPath: edit.path)
      change(edit.document, session: session, rerender: true, afterSelection: selection)
      return true
    }
    return importPasteboardAssets(pasteboard, at: location.position, isDrop: true)
  }
}
