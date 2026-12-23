import AppKit
import KangarooCore

/// The outer stack keeps a stable slot for each run of simple blocks. Offscreen
/// slots retain their measured height but own no TextKit objects.
final class ParagraphPage: NSStackView {
  var indices = 0..<0
  var mounted = false

  func reserve(_ height: CGFloat) {
    mounted = false
    let spacer = NSView()
    spacer.translatesAutoresizingMaskIntoConstraints = false
    addArrangedSubview(spacer)
    spacer.heightAnchor.constraint(equalToConstant: max(1, height)).isActive = true
    spacer.widthAnchor.constraint(equalToConstant: 1).isActive = true
  }
}

extension NativeApp {
  func addParagraphPage(_ indices: Range<Int>, nodes: [JSONValue], mountImmediately: Bool) {
    let page = ParagraphPage()
    page.indices = indices
    configureList(page)
    page.spacing = blocks.spacing
    page.translatesAutoresizingMaskIntoConstraints = false
    blocks.addArrangedSubview(page)
    page.widthAnchor.constraint(equalTo: blocks.widthAnchor).isActive = true
    paragraphPages.append(page)
    let font = CGFloat(typography.editorFontSize)
    let width = blocks.bounds.width > 50 ? blocks.bounds.width : max(320, editorScroll.bounds.width - 80)
    var height: CGFloat = 0
    var margin = page.spacing
    for i in indices {
      let node = nodes[i]
      let heading = EditorHeadingStyle(node, baseSize: font)
      let size = heading?.size ?? font
      let units = node.children.reduce(0) { $0 + max(1, $1["text"].string.utf8.count) }
      let lines = max(1, ceil(CGFloat(units) * size * 0.43 / width))
      if i != indices.lowerBound { height += max(margin, heading?.marginBefore ?? 0) }
      height += lines * size * (heading == nil ? typography.editorLineHeight : 1.25)
      margin = heading?.marginAfter ?? page.spacing
    }
    // Avoid fractional estimates accumulating into a pixel shift each time
    // Auto Layout replaces the spacers with measured paragraphs.
    page.reserve(ceil(height))
    if mountImmediately { mount(page, nodes: nodes) }
  }

  private func mount(_ page: ParagraphPage, nodes: [JSONValue]) {
    guard !page.mounted, page.indices.upperBound <= nodes.count else { return }
    clear(page)
    page.mounted = true
    let first = textViews.count
    renderBlockRange(nodes, indices: page.indices, into: page)
    for view in textViews.dropFirst(first) { styleEditorSelection(view) }
  }

  func scheduleViewportRefresh() {
    guard !rebuilding, !updatingPages, viewportWork == nil,
      !paragraphPages.isEmpty || mediaViews.contains(where: \.needsViewportUpdate) else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.viewportWork = nil
      self.refreshViewport()
    }
    viewportWork = work
    RunLoop.main.perform(inModes: [.common, .eventTracking]) { if !work.isCancelled { work.perform() } }
  }

  func ensureParagraph(at path: [Int]) {
    guard let index = path.first, !paragraphPages.isEmpty,
      let page = paragraphPages.first(where: { $0.indices.contains(index) }), !page.mounted,
      let session = current else { return }
    mount(page, nodes: session.document.children)
    finishPageChanges()
    scheduleViewportRefresh()
  }

  private func finishPageChanges() {
    textViews.sort { $0.nodePath.lexicographicallyPrecedes($1.nodePath) }
    updateOutlineAnchors()
    if let selection = documentSelection { highlightMountedText(selection) }
    window.contentView?.layoutSubtreeIfNeeded()
  }

  func refreshViewport() {
    guard !rebuilding, !updatingPages,
      !paragraphPages.isEmpty || mediaViews.contains(where: \.needsViewportUpdate),
      let canvas = editorScroll.documentView, let session = current else { return }
    updatingPages = true
    defer { updatingPages = false }
    window.contentView?.layoutSubtreeIfNeeded()
    let clip = editorScroll.contentView
    let viewport = clip.bounds
    // A layer-backed offscreen row can scroll into view without a new draw pass.
    // Prepare a small margin ahead of scrolling, independently of text paging.
    let nearby = viewport.insetBy(dx: 0, dy: -180)
    for card in mediaViews where card.needsViewportUpdate {
      guard card.convert(card.bounds, to: canvas).intersects(nearby) else { continue }
      card.prepareFileControls()
      if card.needsRemoteImage { loadRemoteImage(card, session: session) }
    }
    guard !paragraphPages.isEmpty else { return }
    let preload = viewport.insetBy(dx: 0, dy: -max(600, viewport.height * 1.3))
    let retention = preload.insetBy(dx: 0, dy: -160)
    var changed = false
    var anchor: (NSView, CGFloat)?
    let slots = blocks.arrangedSubviews
    // The first visible page can itself be an estimate. Keep the active line
    // fixed when it is visible, otherwise use the first visible slot.
    let active: NSView? = focused ?? selectedMediaPath.flatMap { path in mediaViews.first { $0.path == path } }
    if let active {
      let frame = active.convert(active.bounds, to: canvas)
      if frame.intersects(viewport) { anchor = (active, frame.minY) }
    }
    for slot in slots {
      let frame = slot.convert(slot.bounds, to: canvas)
      if anchor == nil && frame.maxY > viewport.minY { anchor = (slot, frame.minY) }
      guard let page = slot as? ParagraphPage else { continue }
      if frame.intersects(preload) {
        if !page.mounted { mount(page, nodes: session.document.children); changed = true }
      } else if page.mounted && pointerGesture == nil && !frame.intersects(retention) {
        // A paragraph can turn into a list in place. Its text view then lives
        // inside the row, and the list's gap targets must go with the page.
        let views = textViews.filter { $0.nodePath.first.map(page.indices.contains) == true }
        guard !views.contains(where: { $0 === focused || $0 === window.firstResponder || $0.hasMarkedText() }) else { continue }
        textViews.removeAll { $0.nodePath.first.map(page.indices.contains) == true }
        formulaGapContainers = formulaGapContainers.filter { $0.key.first.map(page.indices.contains) != true }
        clear(page)
        page.reserve(frame.height)
        changed = true
      }
    }
    guard changed else { return }
    finishPageChanges()
    if let (view, y) = anchor {
      let delta = view.convert(view.bounds, to: canvas).minY - y
      let bottom = max(0, canvas.bounds.height - viewport.height)
      let destination = viewport.maxY >= canvas.bounds.height - 1 && viewport.minY > 0
        ? bottom : min(bottom, max(0, viewport.minY + delta))
      if abs(destination - clip.bounds.minY) >= 0.5 {
        clip.scroll(to: NSPoint(x: viewport.minX, y: destination))
        editorScroll.reflectScrolledClipView(clip)
      }
    }
  }
}

extension NativeApp {
  func bottomAfterDeletingLine(_ previous: JSONValue, _ document: JSONValue, destination: EditorSelection?) -> CGFloat {
    guard let destination, let index = destination.mediaPath?.first ?? destination.path.first,
      previous.children.count == document.children.count + 1 else { return 0 }
    // Backspace and forward Delete can leave the caret on either neighbor.
    let old = previous.children
    guard [index, index + 1].contains(where: {
      old.indices.contains($0) && old[$0].type == "paragraph" && old[$0].children.isEmpty
    }) else { return 0 }
    return editorScroll.contentView.bounds.maxY
  }

  private func editAnchorView(_ path: [Int]) -> NSView? {
    if let line = textViews.first(where: { $0.nodePath == path }) { return line }
    return mediaViews.first { $0.path == path }
  }

  struct EditAnchor {
    let path: [Int]
    let offset: Int?
    let top: CGFloat

    func frame(in view: NSView, on canvas: NSView) -> NSRect {
      if let offset, let line = view as? BlockTextView, let rect = line.insertionRect(at: offset) {
        return line.convert(rect, to: canvas)
      }
      return view.convert(view.bounds, to: canvas)
    }
  }

  // After the user moves the caret, Undo and Redo can focus a different
  // paragraph. Keep the edited row in place, not the row the caret left.
  func historyEditAnchor(previous: JSONValue, session: Session, destination: EditorSelection?,
    typedPath: [Int]?) -> EditAnchor? {
    guard session === current, session.undo.isUndoing || session.undo.isRedoing,
      let source = focused, let destination, destination.mediaPath == nil,
      destination.formulaGap == nil, destination.tableCells == nil,
      let canvas = editorScroll.documentView else { return nil }
    let target = destination.documentRange.flatMap { point(for: $0.head) } ?? destination
    let document = session.document
    // Compare siblings at the first differing path component. This also
    // handles a blank item within the same list. Splits and joins use their
    // existing surviving-paragraph anchor; wrapping the same row is not a move.
    let shared = zip(source.nodePath, target.path).prefix { $0 == $1 }.count
    guard shared < min(source.nodePath.count, target.path.count),
      previous.children.count == document.children.count else { return nil }
    if shared > 0 {
      let parent = Array(target.path.prefix(shared))
      if previous.node(at: parent).children.count != document.node(at: parent).children.count { return nil }
    }
    let viewport = editorScroll.contentView.bounds
    let candidates = typedPath.map { [$0] } ?? [target.path, source.nodePath]
    for path in candidates {
      let branch = Array(path.prefix(shared + 1))
      guard previous.node(at: branch) != document.node(at: branch),
        let row = textViews.first(where: { $0.nodePath == path })
          ?? textViews.first(where: { $0.nodePath.starts(with: branch) }) else { continue }
      let frame = row.convert(row.bounds, to: canvas)
      guard frame.intersects(viewport) else { continue }
      // The edited row may have gained or lost a list wrapper.
      let newPath = DocumentModel.isTextBlock(document.node(at: row.nodePath))
        ? row.nodePath : session.textBlocks.first(where: { $0.path.starts(with: branch) })?.path
      if let newPath {
        return EditAnchor(path: newPath, offset: nil, top: frame.minY - viewport.minY)
      }
    }
    return nil
  }

  // Text views still represent the old document here, while the session already
  // contains the new one. A list or quote changes paths and may regroup pages.
  func paragraphEditAnchor(before: EditorSelection?, after: EditorSelection?, previous: JSONValue,
    document: JSONValue) -> EditAnchor? {
    guard let before, let after, let canvas = editorScroll.documentView,
      before.tableCells == nil, after.tableCells == nil,
      before.formulaGap == nil, after.formulaGap == nil else { return nil }
    let viewport = editorScroll.contentView.bounds
    let target = after.documentRange.flatMap { point(for: $0.head) } ?? after
    // Cross-block selections have no path. Recover the start against the
    // corresponding document, independently of the direction of the drag.
    let from = before.documentRange.flatMap { point(for: $0.from, in: previous) } ?? before
    let to = after.documentRange.flatMap { point(for: $0.from) } ?? after
    // Pasting text can add several visual lines without adding a paragraph.
    let movedWithinRow = !from.path.isEmpty && from.path == to.path && from.range != to.range
      && previous.node(at: from.path).type == document.node(at: to.path).type
    if !from.path.isEmpty, !to.path.isEmpty,
      previous.children.count != document.children.count || from.path != to.path || movedWithinRow,
      let anchor = survivingRow(from.path, to.path, document: document) {
      return anchor
    }
    if let text = focused, before.mediaPath == nil, after.mediaPath == nil,
      before.documentRange != nil || before.path == text.nodePath,
      !target.path.isEmpty, DocumentModel.isTextBlock(document.node(at: target.path)),
      before.documentRange != nil || after.documentRange != nil || text.nodePath == target.path
        || text.nodePath.first == target.path.first
        || previous.node(at: text.nodePath).children == document.node(at: target.path).children {
      let range = text.selectedRange()
      let head = before.headAtStart ? range.location : NSMaxRange(range)
      let rect = text.convert(text.insertionRect(at: head) ?? text.bounds, to: canvas)
      guard rect.intersects(viewport) else { return nil }
      let offset = target.headAtStart ? target.range.location : NSMaxRange(target.range)
      return EditAnchor(path: target.path, offset: offset, top: rect.minY - viewport.minY)
    }
    return nil
  }

  // A split, join or multi-line replacement keeps the earlier row in place
  // and allows the insertion point to advance naturally within the viewport.
  private func survivingRow(_ from: [Int], _ to: [Int], document: JSONValue) -> EditAnchor? {
    let path = from.lexicographicallyPrecedes(to) ? from : to
    let node = document.node(at: path)
    guard let canvas = editorScroll.documentView, let line = editAnchorView(path),
      DocumentModel.isTextBlock(node) || MediaEditing.selectableTypes.contains(node.type)
    else { return nil }
    let viewport = editorScroll.contentView.bounds
    let frame = line.convert(line.bounds, to: canvas)
    guard frame.intersects(viewport) else { return nil }
    return EditAnchor(path: path, offset: nil, top: frame.minY - viewport.minY)
  }

  // Thumbnails can finish after the user has moved to a different row or
  // tab. Measure only the currently visible editor, at completion time.
  func layoutPreviewAboveCaret(_ card: NativeMediaCard) {
    guard !rebuilding, !updatingPages, let canvas = editorScroll.documentView,
      let line = focused, card.window === window, !card.isHiddenOrHasHiddenAncestor, card.isDescendant(of: canvas),
      line.isDescendant(of: canvas), card.path.lexicographicallyPrecedes(line.nodePath) else { return }
    let viewport = editorScroll.contentView.bounds
    // A newly dropped image may expand on its first draw. Following the
    // caret below it would undo the drop anchor. Resume tracking on input.
    if let drop = lastAssetDrop, drop.revision == viewportRevision,
      drop.interaction == window.lastInteraction,
      card.convert(card.bounds, to: canvas).intersects(viewport) { return }
    let frame = line.convert(line.bounds, to: canvas)
    guard frame.intersects(viewport) else { return }
    window.contentView?.layoutSubtreeIfNeeded()
    let delta = line.convert(line.bounds, to: canvas).minY - frame.minY
    if abs(delta) >= 0.5 {
      scrollDocument(to: viewport.minY + delta)
      checkDeferredLayout(EditAnchor(path: line.nodePath, offset: nil, top: frame.minY - viewport.minY),
        line: line, canvas: canvas)
    }
  }

  // Disk updates and cancelled input can rebuild the page without moving
  // the user's reading position. The caret may be far outside the viewport.
  func renderKeepingViewport(selection: EditorSelection?, preferTop: Bool = false, previous: JSONValue? = nil) {
    let viewport = editorScroll.contentView.bounds
    func visible(_ view: NSView, _ path: [Int]) -> EditAnchor? {
      guard let canvas = editorScroll.documentView else { return nil }
      let frame = view.convert(view.bounds, to: canvas)
      guard frame.intersects(viewport) else { return nil }
      return EditAnchor(path: path, offset: nil, top: frame.minY - viewport.minY)
    }
    lazy var text = textViews.lazy.compactMap { visible($0, $0.nodePath) }.first
    lazy var media = mediaViews.lazy.compactMap { visible($0, $0.path) }.first
    let anchor: EditAnchor?
    if preferTop {
      // A drop may split the paragraph or push the old caret below a tall
      // image. Keep the topmost visible block fixed instead of following it.
      anchor = [text, media].compactMap { $0 }.min { $0.top < $1.top }
    } else {
      anchor = focused.flatMap { visible($0, $0.nodePath) } ?? text ?? media
    }
    let bottom = viewport.minY > 0 ? viewport.maxY : 0
    if let previous, let session = current, updateMediaRange(from: previous, in: session) {
      editorPage.retainVisibleBottom(bottom)
    } else {
      render(retainingBottom: bottom)
    }
    if let anchor {
      restoreParagraphAnchor(anchor, selection: selection, revealCaret: false)
    } else {
      restoreSelection(selection, reveal: false)
      window.contentView?.layoutSubtreeIfNeeded()
      scrollDocument(to: viewport.minY)
    }
  }

  // A layout pass can shorten the scroll range after a line is deleted.
  // Reserve only the missing space needed to keep this visible row still.
  private func scrollToAnchor(_ y: CGFloat, on canvas: NSView) {
    let height = editorScroll.contentView.bounds.height
    let missing = y + height - canvas.bounds.height
    if missing >= 0.5, missing <= height {
      editorPage.retainVisibleBottom(y + height)
      window.contentView?.layoutSubtreeIfNeeded()
    }
    scrollDocument(to: y)
  }

  func restoreParagraphAnchor(_ anchor: EditAnchor, selection: EditorSelection?, revealCaret: Bool = true,
    pagesRebuilt: Bool = true) {
    restoreSelection(selection, reveal: false)
    ensureParagraph(at: anchor.path)
    window.contentView?.layoutSubtreeIfNeeded()
    guard let canvas = editorScroll.documentView,
      let line = editAnchorView(anchor.path) else {
      if revealCaret, let text = focused { text.scrollRangeToVisible(text.selectedRange()) }
      return
    }
    func align() {
      let frame = anchor.frame(in: line, on: canvas)
      var y = frame.minY - anchor.top
      if revealCaret, let text = focused {
        let caret = anchor.offset != nil && text === line ? frame
          : text.convert(text.insertionRect(at: text.selectedRange().location) ?? text.bounds, to: canvas)
        y = min(caret.minY, max(y, caret.maxY - editorScroll.contentView.bounds.height))
      }
      let scale = window.backingScaleFactor
      scrollToAnchor((y * scale).rounded() / scale, on: canvas)
    }
    align()
    if pagesRebuilt && !paragraphPages.isEmpty {
      refreshViewport()
      guard line.isDescendant(of: canvas) else { return }
      // Reapply the original position after placeholders become measured pages.
      // Incremental edits already have measured rows in the active page.
      align()
    }
    checkDeferredLayout(anchor, line: line, canvas: canvas)
  }

  // AppKit may adjust the clip origin independently of the row during
  // deferred layout. Compare screen positions, cancelling on user input
  // or an explicit navigation command, including another edit.
  private func checkDeferredLayout(_ anchor: EditAnchor, line: NSView, canvas: NSView) {
    let revision = viewportRevision
    let interaction = window.lastInteraction
    let top = anchor.frame(in: line, on: canvas).minY - editorScroll.contentView.bounds.minY
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self, weak line, weak canvas] in
      guard let self, let line, let canvas, line.isDescendant(of: canvas),
        self.window?.lastInteraction == interaction, self.viewportRevision == revision else { return }
      self.window.contentView?.layoutSubtreeIfNeeded()
      let y = anchor.frame(in: line, on: canvas).minY - top
      if abs(y - self.editorScroll.contentView.bounds.minY) >= 0.5 { self.scrollToAnchor(y, on: canvas) }
    }
  }

  // Reformatting one text block does not invalidate other pages, media
  // decoders, or attachment sidebar rows. Only reuse slots with stable paths.
  func updateFormattedBlock(from previous: JSONValue, in session: Session, at index: Int) -> Bool {
    guard session === current, !rebuilding, !updatingPages, attachmentNameEditor == nil,
      let line = textViews.first(where: { $0.nodePath.first == index }) else { return false }
    let old = previous.children, new = session.document.children
    guard old.count == new.count, old.indices.contains(index), old[index] != new[index] else { return false }
    // A list split, merge or indent can change all item paths within this
    // wrapper. Replace the whole wrapper, leaving sibling pages intact.
    func textOnly(_ node: JSONValue) -> Bool {
      switch node.type {
      case "paragraph", "heading", "codeBlock": return true
      case "blockquote", "bulletList", "orderedList", "taskList", "listItem", "taskItem":
        return node.children.allSatisfy(textOnly)
      default: return false
      }
    }
    guard textOnly(old[index]), textOnly(new[index]),
      !textViews.contains(where: { $0.nodePath.first == index && $0.hasMarkedText() }),
      old[..<index] == new[..<index], old[(index + 1)...] == new[(index + 1)...] else { return false }
    let row: NSView = formulaGapContainers[[index]] ?? (line.enclosingScrollView as? NativeCodeScrollView) ?? line
    guard let stack = row.superview as? NSStackView, stack === blocks || stack is ParagraphPage,
      let slot = stack.arrangedSubviews.firstIndex(of: row) else { return false }
    let headingChanged = old[index].type == "heading" || new[index].type == "heading"
    let rows = stack.arrangedSubviews
    if headingChanged {
      // At page boundaries or after media, the outer stack owns the margins.
      if stack !== blocks && (slot == 0 || slot == rows.count - 1) { return false }
      if slot > 0 && rows[slot - 1] is MediaCardRow { return false }
    }
    let spacing = stack.customSpacing(after: row)
    rebuilding = true
    defer { rebuilding = false }
    pointerGesture = nil
    clearDocumentSelection()
    formulaGapContainers = formulaGapContainers.filter { $0.key.first != index }
    stack.removeArrangedSubview(row)
    row.removeFromSuperview()
    textViews.removeAll { $0.nodePath.first == index }
    let count = textViews.count
    render(new[index], path: [index], into: stack, textIndex: slot)
    if headingChanged {
      let size = CGFloat(typography.editorFontSize)
      func gap(_ left: Int) -> CGFloat {
        max(EditorHeadingStyle(new[left], baseSize: size)?.marginAfter ?? stack.spacing,
          EditorHeadingStyle(new[left + 1], baseSize: size)?.marginBefore ?? 0)
      }
      if slot > 0 { stack.setCustomSpacing(gap(index - 1), after: rows[slot - 1]) }
      if slot + 1 < rows.count { stack.setCustomSpacing(gap(index), after: stack.arrangedSubviews[slot]) }
    } else {
      stack.setCustomSpacing(spacing, after: stack.arrangedSubviews[slot])
    }
    for replacement in textViews.dropFirst(count) { styleEditorSelection(replacement) }
    textViews.sort { $0.nodePath.lexicographicallyPrecedes($1.nodePath) }
    return true
  }

  // One paragraph can become several on paste, and vice versa on deletion.
  // Only shift siblings whose handlers read their current path at action time.
  func updateParagraphRange(from previous: JSONValue, in session: Session,
    destination: EditorSelection?) -> Bool {
    guard current === session, !rebuilding, !updatingPages, attachmentNameEditor == nil,
      selectedTableCells == nil, selectedMediaPath == nil,
      let text = focused, !text.hasMarkedText(), text.nodePath.count == 1,
      let destination, destination.mediaPath == nil, destination.formulaGap == nil else { return false }
    let old = previous.children, new = session.document.children
    let delta = new.count - old.count
    guard delta != 0, abs(delta) < 32, (old.count >= 256) == (new.count >= 256) else { return false }
    let target = destination.documentRange.flatMap { point(for: $0.head) } ?? destination
    guard target.path.count == 1 else { return false }
    let start = min(text.nodePath[0], target.path[0])
    let oldEnd = start + 1 + max(0, -delta), newEnd = oldEnd + delta
    guard start >= 0, oldEnd <= old.count,
      old[start..<oldEnd].allSatisfy({ $0.type == "paragraph" }),
      new[start..<newEnd].allSatisfy({ $0.type == "paragraph" }),
      old[..<start] == new[..<start], old[oldEnd...] == new[newEnd...],
      old[oldEnd...].allSatisfy({ $0.type == "paragraph" || $0.type == "heading" || MediaEditing.types.contains($0.type) }),
      let stack = text.superview as? NSStackView,
      stack === blocks || stack is ParagraphPage else { return false }
    let page = stack as? ParagraphPage
    let offset = start - (page?.indices.lowerBound ?? 0)
    let rows = stack.arrangedSubviews
    if let page, !page.mounted || page.indices.count + delta > 32 { return false }
    guard offset >= 0, offset + oldEnd - start <= rows.count else { return false }
    let removed = rows[offset..<(offset + oldEnd - start)]
    guard zip(removed, start..<oldEnd).allSatisfy({ ($0 as? BlockTextView)?.nodePath == [$1] }),
      removed.contains(where: { $0 === text }) else { return false }
    let origin = editorScroll.contentView.bounds.minY
    let spacing = stack.customSpacing(after: removed.last!)
    rebuilding = true
    defer { rebuilding = false }
    pointerGesture = nil
    clearDocumentSelection()
    for row in removed {
      stack.removeArrangedSubview(row)
      row.removeFromSuperview()
    }
    textViews.removeAll { line in removed.contains { $0 === line } }
    for line in textViews where (line.nodePath.first ?? -1) >= oldEnd { line.nodePath[0] += delta }
    for card in mediaViews where (card.path.first ?? -1) >= oldEnd { card.shiftTopLevelIndex(by: delta) }
    for row in attachmentRows where row.session === session { row.shiftReference(startingAt: oldEnd, by: delta) }
    for slot in paragraphPages where slot.indices.upperBound > start {
      let lower = slot.indices.lowerBound + (slot === page ? 0 : delta)
      slot.indices = lower..<(slot.indices.upperBound + delta)
    }
    for index in start..<newEnd {
      render(new[index], path: [index], into: stack, textIndex: offset + index - start)
      if let line = textViews.last { styleEditorSelection(line) }
    }
    stack.setCustomSpacing(spacing, after: stack.arrangedSubviews[offset + newEnd - start - 1])
    textViews.sort { $0.nodePath.lexicographicallyPrecedes($1.nodePath) }
    window.contentView?.layoutSubtreeIfNeeded()
    if editorScroll.contentView.bounds.minY != origin { scrollDocument(to: origin) }
    return true
  }

  // Editing the end of a media-rich note must not unload the
  // already measured images, movies and PDF pages above the insertion point.
  func updateParagraphTail(from previous: JSONValue, in session: Session) -> Bool {
    guard current === session, !rebuilding, !updatingPages, attachmentNameEditor == nil,
      selectedTableCells == nil, selectedMediaPath == nil,
      let text = focused, !text.hasMarkedText(), text.nodePath.count == 1,
      text.superview === blocks || text.superview is ParagraphPage,
      let index = text.nodePath.first else { return false }
    let old = previous.children, new = session.document.children
    guard index < old.count,
      old[index].type == "paragraph", new.last?.type == "paragraph" else { return false }
    var start = 0
    while start < min(old.count, new.count), old[start] == new[start] { start += 1 }
    // A drag may end at either edge. Deleting just the text keeps the block
    // count unchanged, while a range including separators removes whole blocks.
    guard start > 0, start < max(old.count, new.count), max(new.count, old.count) - start <= 24,
      old[start...].allSatisfy({ $0.type == "paragraph" }),
      new[start...].allSatisfy({ $0.type == "paragraph" }) else { return false }
    // Large documents group several paragraphs into one stack. Rebuild from
    // the first affected page boundary so its indices and height stay valid.
    var removed: [NSView] = []
    var cursor = old.count
    for view in blocks.arrangedSubviews.reversed() {
      if cursor <= start { break }
      if let page = view as? ParagraphPage, page.indices.upperBound == cursor {
        cursor = page.indices.lowerBound
      } else if let line = view as? BlockTextView, line.nodePath == [cursor - 1] {
        cursor -= 1
      } else { return false }
      removed.append(view)
    }
    guard cursor <= start else { return false }
    let origin = editorScroll.contentView.bounds.minY
    rebuilding = true
    defer { rebuilding = false }
    pointerGesture = nil
    clearDocumentSelection()
    for view in removed {
      blocks.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    paragraphPages.removeAll { $0.indices.lowerBound >= cursor }
    textViews.removeAll { ($0.nodePath.first ?? -1) >= cursor }
    let count = textViews.count
    renderBlockRange(new, indices: cursor..<new.count, into: blocks)
    for view in textViews.dropFirst(count) { styleEditorSelection(view) }
    for page in paragraphPages where page.indices.lowerBound >= cursor {
      mount(page, nodes: new)
    }
    window.contentView?.layoutSubtreeIfNeeded()
    if editorScroll.contentView.bounds.minY != origin { scrollDocument(to: origin) }
    return true
  }
}
