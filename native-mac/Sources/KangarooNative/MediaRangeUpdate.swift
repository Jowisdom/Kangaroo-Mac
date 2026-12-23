import AppKit
import KangarooCore

extension NativeApp {
  // Keep the TextKit views and loaded previews on either side of a media edit.
  // A virtual page is a single stack row, even when its text is mounted.
  func updateMediaRange(from previous: JSONValue, in session: Session) -> Bool {
    guard current === session, !rebuilding, !updatingPages, attachmentNameEditor == nil,
      focused?.hasMarkedText() != true, pendingComposition == nil else { return false }
    let old = previous.children, new = session.document.children
    let delta = new.count - old.count
    var start = 0, end = old.count
    while start < min(old.count, new.count), old[start] == new[start] { start += 1 }
    while end > start, end + delta > start, old[end - 1] == new[end + delta - 1] { end -= 1 }
    func hasMedia(_ node: JSONValue) -> Bool {
      MediaEditing.types.contains(node.type) || node.children.contains(where: hasMedia)
    }
    guard old[start..<end].contains(where: hasMedia) || new[start..<(end + delta)].contains(where: hasMedia)
    else { return false }

    // When a single card is dragged within the note the intervening rows
    // merely shift by one. The dragged card needs a fresh drag token.
    var kept = start..<start, shift = 0
    if delta == 0, end - start >= 2, let path = selectedMediaPath, path.count == 1 {
      if path[0] == start, old[start] == new[end - 1], old[(start + 1)..<end] == new[start..<(end - 1)] {
        kept = (start + 1)..<end
        shift = -1
      } else if path[0] == end - 1, old[end - 1] == new[start], old[start..<(end - 1)] == new[(start + 1)..<end] {
        kept = start..<(end - 1)
        shift = 1
      }
    }
    // Leave bulk rich-text pastes to the paginated document renderer.
    if kept.isEmpty, end + delta - start >= 48,
      new[start..<(end + delta)].contains(where: { $0.type == "heading" || !$0.children.isEmpty }) {
      return false
    }
    let rows = blocks.arrangedSubviews
    var cursor = 0
    var remove = IndexSet()
    var retained = [Int: NSView]()
    var offsets = [Int?](repeating: nil, count: old.count)
    for (i, row) in rows.enumerated() {
      let span = (row as? ParagraphPage)?.indices ?? (cursor..<(cursor + 1))
      guard span.lowerBound == cursor, span.upperBound <= old.count else { return false }
      cursor = span.upperBound
      let offset: Int
      if cursor <= start { offset = 0 }
      else if span.lowerBound >= end { offset = delta }
      else if kept.contains(span.lowerBound), cursor <= kept.upperBound { offset = shift }
      else { remove.insert(i); continue }
      // Nested list and table callbacks capture absolute paths. Rebind
      // these wrappers when shifted, leaving other cards live.
      if offset != 0, !(row is BlockTextView), !(row is NativeMediaCard), !(row is MediaCardRow),
        !(row is ParagraphPage && old[span].allSatisfy({ $0.type == "paragraph" || $0.type == "heading" })) {
        remove.insert(i)
        continue
      }
      retained[span.lowerBound + offset] = row
      for index in span { offsets[index] = offset }
    }
    guard cursor == old.count else { return false }
    func discarded(_ path: [Int]) -> Bool {
      guard let index = path.first else { return true }
      return !offsets.indices.contains(index) || offsets[index] == nil
    }
    viewportRevision &+= 1
    rebuilding = true
    defer {
      rebuilding = false
      scheduleViewportRefresh()
    }
    pointerGesture = nil
    todoJumpHighlight?.removeFromSuperview()
    editorScroll.showInsertionIndicator(nil)
    clearDocumentSelection()
    clearTableSelection()
    clearMediaSelection()
    if let line = focused, discarded(line.nodePath) { focused = nil }
    textViews.removeAll { discarded($0.nodePath) }
    mediaViews.removeAll { card in
      guard discarded(card.path) else { return false }
      card.stop()
      return true
    }
    formulaGapContainers = formulaGapContainers.filter { !discarded($0.key) }
    tableViews = tableViews.filter { !discarded($0.key) }
    paragraphPages.removeAll { offsets[$0.indices.lowerBound] == nil }
    for line in textViews { line.nodePath[0] += offsets[line.nodePath[0]]! }
    for card in mediaViews { card.shiftTopLevelIndex(by: offsets[card.path[0]]!) }
    for page in paragraphPages {
      let shift = offsets[page.indices.lowerBound]!
      page.indices = (page.indices.lowerBound + shift)..<(page.indices.upperBound + shift)
    }
    for i in remove.reversed() {
      blocks.removeArrangedSubview(rows[i])
      rows[i].removeFromSuperview()
    }
    let count = textViews.count, cards = mediaViews.count
    let size = CGFloat(typography.editorFontSize)
    var index = 0, position = 0
    while index < new.count {
      let row: NSView
      if let existing = retained[index] {
        row = existing
      } else {
        render(new[index], path: [index], into: blocks, textIndex: position)
        row = blocks.arrangedSubviews[position]
      }
      (row as? MediaCardRow)?.setFirst(position == 0)
      position += 1
      index = (row as? ParagraphPage)?.indices.upperBound ?? (index + 1)
      let last = new[index - 1]
      let margin = last.type == "kangarooPdf" ? max(blocks.spacing, 7.2)
        : EditorHeadingStyle(last, baseSize: size)?.marginAfter ?? blocks.spacing
      let before = index < new.count ? EditorHeadingStyle(new[index], baseSize: size)?.marginBefore ?? 0 : 0
      let gap = max(margin, before)
      if blocks.customSpacing(after: row) != gap { blocks.setCustomSpacing(gap, after: row) }
    }
    // Resolve the new image's aspect ratio before restoring the scroll anchor.
    if mediaViews.count == cards + 1, let card = mediaViews.last, card.isImage {
      card.loadPreviewIfNeeded()
    }
    for line in textViews.dropFirst(count) { styleEditorSelection(line) }
    textViews.sort { $0.nodePath.lexicographicallyPrecedes($1.nodePath) }
    mediaViews.sort { $0.path.lexicographicallyPrecedes($1.path) }
    session.attachmentLocations.observe(session, paths: AttachmentLocations.paths(session.document), rendered: mediaViews)
    rebuildAttachmentSidebar(repaint: false)
    if attachmentPane.superview != nil { paintTheme(skipEditor: true) }
    refreshTitle()
    updateOutline()
    searchSidebar.documentChanged()
    return true
  }
}
