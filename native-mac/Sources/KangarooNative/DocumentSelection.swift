import AppKit
import KangarooCore

struct DocumentSelection: Equatable {
  var anchor: Int
  var head: Int
  var from: Int { min(anchor, head) }
  var to: Int { max(anchor, head) }
}

struct DocumentPointerGesture {
  let session: Session
  let document: JSONValue
  let start: DocumentSelection
  let granularity: Int
  let fixedAnchor: Int?
  var table: TablePointerGesture? = nil
}

extension NativeApp {
  func clearDocumentSelection() {
    inlineMathSelected = false
    if !isMovingVertically {
      verticalPreferredX = nil
      verticalCodeColumn = nil
    }
    guard documentSelection != nil else { return }
    documentSelection = nil
    for card in mediaViews { card.rangeSelected = false }
    for text in textViews {
      text.layoutManager?.removeTemporaryAttribute(
        .backgroundColor,
        forCharacterRange: NSRange(location: 0, length: (text.string as NSString).length))
    }
  }
  func point(for position: Int, in document: JSONValue? = nil) -> EditorSelection? {
    guard let entries = document.map({ DocumentModel.textBlocks(in: $0) }) ?? current?.textBlocks,
      !entries.isEmpty else { return nil }
    // Text blocks are disjoint and ordered. In a gap, prefer the earlier
    // block on equal distances, as for a linear nearest-block search.
    var lower = 0, upper = entries.count
    while lower < upper {
      let mid = (lower + upper) / 2
      if entries[mid].start <= position { lower = mid + 1 } else { upper = mid }
    }
    var entry = entries[max(0, lower - 1)]
    if lower < entries.count,
      entries[lower].start - position < position - entry.start - entry.length {
      entry = entries[lower]
    }
    return EditorSelection(
      path: entry.path,
      range: NSRange(location: min(entry.length, max(0, position - entry.start)), length: 0))
  }
  func applyDocumentSelection(_ requested: DocumentSelection) {
    guard let session = current else { return }
    let normalized = try? DocumentModel.normalizeTableTextSelection(
      session.document, anchor: requested.anchor, head: requested.head)
    let selection =
      normalized.map { DocumentSelection(anchor: $0.anchor, head: $0.head) } ?? requested
    updatingDocumentSelection = true
    defer {
      updatingDocumentSelection = false
      refreshFormatTools()
    }
    clearTableSelection()
    clearMediaSelection()
    clearDocumentSelection()
    for text in textViews where text.selectedRange() != NSRange(location: 0, length: 0) {
      text.setSelectedRange(NSRange(location: 0, length: 0))
    }
    let caret = point(for: selection.head)
    if let caret { ensureParagraph(at: caret.path) }
    if let caret,
      let head = textViews.first(where: { $0.nodePath == caret.path })
    {
      window.makeFirstResponder(head)
      head.setSelectedRange(caret.range)
      focused = head
    } else {
      focused = nil
      window.makeFirstResponder(mediaViews.first)
    }
    if selection.from == selection.to { return }
    documentSelection = selection
    for card in mediaViews {
      if let range = mediaRange(card.path) {
        card.rangeSelected = range.from < selection.to && range.to > selection.from
      }
    }
    highlightMountedText(selection)
  }
  func highlightMountedText(_ selection: DocumentSelection) {
    guard let session = current else { return }
    let visible = Dictionary(textViews.map { ($0.nodePath, $0) }, uniquingKeysWith: { first, _ in first })
    for entry in session.textBlocks {
      if entry.start >= selection.to { break }
      guard let text = visible[entry.path] else { continue }
      let start = max(selection.from, entry.start)
      let end = min(selection.to, entry.start + entry.length)
      if end > start {
        text.layoutManager?.addTemporaryAttribute(
          .backgroundColor, value: Self.editorSelectionColor,
          forCharacterRange: NSRange(location: start - entry.start, length: end - start))
      }
    }
  }
  func handleDocumentPointer(_ origin: BlockTextView, event: NSEvent, dragging: Bool) -> Bool {
    guard !origin.hasMarkedText(), let session = current,
      textViews.contains(where: { $0 === origin })
    else { return false }
    if dragging, let gesture = pointerGesture,
      gesture.session !== session || gesture.document != session.document
    {
      return true
    }
    if dragging && pointerGesture == nil { return true }
    if focused !== origin && focused?.hasMarkedText() == true {
      focused?.unmarkText()
      guard current === session, textViews.contains(where: { $0 === origin }) else { return true }
    }
    if dragging && dragTablePointerSelection(event: event) {
      _ = editorScroll.contentView.autoscroll(with: event)
      return true
    }
    let target: BlockTextView
    if dragging {
      target =
        textViews.min { a, b in
          func distance(_ text: BlockTextView) -> CGFloat {
            let point = text.convert(event.locationInWindow, from: nil)
            let dx = max(-point.x, point.x - text.bounds.width, 0)
            let dy = max(-point.y, point.y - text.bounds.height, 0)
            return dx * dx + dy * dy
          }
          return distance(a) < distance(b)
        } ?? origin
    } else {
      target = origin
    }
    let offset = min(
      (target.string as NSString).length,
      target.characterIndexForInsertion(at: target.convert(event.locationInWindow, from: nil)))
    guard
      let position = try? DocumentModel.position(
        in: session.document, path: target.nodePath, offset: offset)
    else { return false }
    let clicks = min(3, max(1, event.clickCount))
    let granularity =
      dragging
      ? pointerGesture?.granularity ?? 1
      : (clicks == 2 && event.modifierFlags.contains(.shift) ? 1 : clicks)
    let hit: DocumentSelection
    if granularity == 1 {
      hit = DocumentSelection(anchor: position, head: position)
    } else if granularity == 2 && offset == (target.string as NSString).length,
      tableContext(target) != nil
    {
      // Chromium does not select a paragraph separator inside a table cell.
      hit = DocumentSelection(anchor: position, head: position)
    } else if granularity == 2 && offset == (target.string as NSString).length,
      let entry = session.textBlocks.first(where: {
        $0.start > position
      })
    {
      // Chromium selects the paragraph separator when the nearest insertion
      // point lies after its final word; a document end instead selects the word.
      let nextIsCell =
        textViews.first(where: { $0.nodePath == entry.path }).flatMap { tableContext($0) } != nil
      hit = DocumentSelection(anchor: position, head: nextIsCell ? position : entry.start)
    } else {
      let range = target.pointerSelectionRange(
        at: target.convert(event.locationInWindow, from: nil), paragraphs: granularity == 3)
      guard
        let start = try? DocumentModel.position(
          in: session.document, path: target.nodePath, offset: range.location),
        let end = try? DocumentModel.position(
          in: session.document, path: target.nodePath, offset: NSMaxRange(range))
      else { return false }
      hit = DocumentSelection(anchor: start, head: end)
    }
    if !dragging {
      pointerGesture = DocumentPointerGesture(
        session: session, document: session.document, start: hit,
        granularity: granularity,
        fixedAnchor: granularity != 3 && event.modifierFlags.contains(.shift)
          ? activeDocumentRange()?.anchor : nil,
        table: initialTablePointer(origin, event: event))
      if beginTablePointerSelection(event: event) { return true }
      if clicks == 1, !event.modifierFlags.contains(.shift), let offset = linkOffset(target, event: event),
        target.isInlineFormula(at: offset) {
        restoreSelection(EditorSelection(path: target.nodePath, range: .init(location: offset, length: 1), inlineMathNode: true))
        return true
      }
    }
    guard let gesture = pointerGesture else { return false }
    let selection: DocumentSelection
    if let anchor = gesture.fixedAnchor {
      selection = DocumentSelection(anchor: anchor, head: position < anchor ? hit.from : hit.to)
    } else if hit.from < gesture.start.from {
      selection = DocumentSelection(anchor: gesture.start.to, head: hit.from)
    } else {
      selection = DocumentSelection(anchor: gesture.start.from, head: hit.to)
    }
    applyDocumentSelection(selection)
    if dragging { _ = editorScroll.contentView.autoscroll(with: event) }
    return true
  }
  func selectEntireDocument() {
    guard let session = current else { return }
    applyDocumentSelection(
      DocumentSelection(anchor: 0, head: DocumentModel.contentSize(session.document)))
  }
  func activeDocumentRange() -> DocumentSelection? {
    if let documentSelection { return documentSelection }
    guard let session = current else { return nil }
    if let gap = formulaGap, let position = formulaGapPosition(gap, in: session.document) {
      return DocumentSelection(anchor: position, head: position)
    }
    if let path = selectedMediaPath { return mediaRange(path) }
    guard let text = focused,
      let start = try? DocumentModel.position(
        in: session.document, path: text.nodePath, offset: text.selectedRange().location)
    else { return nil }
    let end = start + text.selectedRange().length
    return text.selectionAnchorOffset == NSMaxRange(text.selectedRange())
      && text.selectedRange().length > 0
      ? DocumentSelection(anchor: end, head: start) : DocumentSelection(anchor: start, head: end)
  }
  @discardableResult func replaceDocumentSelection(with text: String, softBreak: Bool = false)
    -> Bool
  {
    guard let selection = documentSelection, let session = current, session.store.warning == nil
    else { return false }
    do {
      let entries = session.textBlocks
      let start = entries.first {
        $0.start <= selection.from && selection.from <= $0.start + $0.length
      }
      let source = start.map { RichText.decode($0.node) }
      var marks: [JSONValue] = []
      if let source, source.length > 0, let start,
        let data = source.attribute(
          .sourceNode, at: min(source.length - 1, max(0, selection.from - start.start)),
          effectiveRange: nil) as? Data,
        let node = try? JSONDecoder().decode(JSONValue.self, from: data)
      {
        marks = node["marks"].array
      }
      let all = selection.from == 0 && selection.to == DocumentModel.contentSize(session.document)
      let edit: FittedDocumentEdit
      if softBreak && start?.node.type != "codeBlock" {
        let lineBreak: JSONValue = .object(["type": .string("hardBreak")])
        let nodes: [JSONValue] =
          all
          ? [.object(["type": .string("paragraph"), "content": .array([lineBreak])])] : [lineBreak]
        edit = try DocumentModel.replaceRange(
          session.document, from: selection.from, to: selection.to,
          with: DocumentSlice(content: nodes))
      } else {
        edit = try DocumentModel.replaceTextEdit(
          session.document, from: selection.from, to: selection.to, text: text, marks: marks)
      }
      let document = edit.document
      let position: Int
      if all {
        position = DocumentModel.textBlocks(in: document).last.map { $0.start + $0.length } ?? 0
      } else if text.isEmpty, !softBreak, start?.start == selection.from,
        edit.caret == selection.from - 1, entries.contains(where: { $0.start == selection.to }) {
        // Whole paragraphs are removed at a block boundary. The two adjacent
        // text positions are equally close. Keep the surviving line's start.
        position = selection.from
      } else {
        position = edit.caret
      }
      // Restoring the old selection first can scroll to a different paragraph
      // when the selected line (including its separator) no longer exists.
      let caret = point(for: position, in: document)
      if document == session.document {
        restoreSelection(caret)
      } else {
        change(document, session: session, rerender: true, afterSelection: caret)
      }
      return true
    } catch {
      show(error)
      return true
    }
  }
  /// Let AppKit choose word boundaries for local selections. Once a range spans
  /// text views, the active text view only owns its head, so retain the anchor here.
  func moveTextUnit(_ text: BlockTextView, forward: Bool, extending: Bool, paragraph: Bool) -> Bool {
    guard focused === text, !text.hasMarkedText(), let session = current,
      let selection = activeDocumentRange(),
      let start = try? DocumentModel.position(in: session.document, path: text.nodePath, offset: 0)
    else { return false }
    let string = text.string as NSString, length = string.length
    let offset = min(length, max(0, selection.head - start))
    let edge = forward ? offset == length : offset == 0
    if documentSelection == nil && (!edge || (!extending && selection.from != selection.to)) {
      return false
    }
    if edge || !extending {
      return moveAcrossDocument(text, forward: forward, extending: extending)
    }
    let next: Int
    if paragraph {
      let index = forward ? offset : offset - 1
      let range = string.paragraphRange(for: NSRange(location: index, length: 0))
      next = forward ? NSMaxRange(range) : range.location
    } else {
      next = text.attributedString().nextWord(from: offset, forward: forward)
    }
    guard next >= 0, next <= length, next != offset else {
      return moveAcrossDocument(text, forward: forward, extending: extending)
    }
    applyDocumentSelection(DocumentSelection(anchor: selection.anchor, head: start + next))
    if let focused { focused.scrollRangeToVisible(focused.selectedRange()) }
    return true
  }

  func moveAcrossDocument(_ text: BlockTextView, forward: Bool, extending: Bool) -> Bool {
    guard !text.hasMarkedText(), let session = current else { return false }
    let entries = session.textBlocks
    guard let index = entries.firstIndex(where: { $0.path == text.nodePath }),
      let range = activeDocumentRange()
    else { return false }
    if documentSelection != nil && !extending {
      applyDocumentSelection(
        DocumentSelection(
          anchor: forward ? range.to : range.from, head: forward ? range.to : range.from))
      return true
    }
    let entry = entries[index]
    let offset = min(entry.length, max(0, range.head - entry.start))
    if moveAtTableBoundary(
      text, horizontal: true, forward: forward, extending: extending,
      atVisualEdge: forward ? offset == entry.length : offset == 0)
    {
      return true
    }
    let position: Int
    if forward && offset < entry.length {
      let part = (text.string as NSString).rangeOfComposedCharacterSequence(at: offset)
      position = entry.start + NSMaxRange(part)
    } else if !forward && offset > 0 {
      position =
        entry.start
        + (text.string as NSString).rangeOfComposedCharacterSequence(at: offset - 1).location
    } else {
      let next = index + (forward ? 1 : -1)
      let candidate = mediaViews.compactMap { card -> (NativeMediaCard, DocumentSelection)? in
        guard let range = mediaRange(card.path),
          forward ? range.from >= entry.start + entry.length : range.to <= entry.start
        else { return nil }
        return (card, range)
      }.sorted { forward ? $0.1.from < $1.1.from : $0.1.to > $1.1.to }.first
      if let candidate,
        !entries.indices.contains(next)
          || (forward
            ? candidate.1.from < entries[next].start
            : candidate.1.to > entries[next].start + entries[next].length)
      {
        if extending {
          applyDocumentSelection(
            DocumentSelection(
              anchor: range.anchor, head: forward ? candidate.1.to : candidate.1.from))
        } else {
          selectMedia(candidate.0.path)
        }
        return true
      }
      guard entries.indices.contains(next) else { return true }
      position = entries[next].start + (forward ? 0 : entries[next].length)
    }
    applyDocumentSelection(
      DocumentSelection(anchor: extending ? range.anchor : position, head: position))
    focused?.scrollRangeToVisible(focused!.selectedRange())
    return true
  }
}

extension BlockTextView {
  func pointerSelectionRange(at point: NSPoint, paragraphs: Bool) -> NSRange {
    let length = (string as NSString).length
    if paragraphs || length == 0 { return NSRange(location: 0, length: length) }
    let index = min(length - 1, characterIndexForInsertion(at: point))
    var range = selectionRange(
      forProposedRange: NSRange(location: index, length: 0), granularity: .selectByWord)
    // Blink asks its word iterator for preceding(offset + 1). At the start of
    // a surrogate pair this includes the preceding token. Preserve that
    // existing selection behavior without ever splitting the Unicode scalar.
    if index > 0, range.location == index,
      (0xD800...0xDBFF).contains((string as NSString).character(at: index))
    {
      let previous = selectionRange(
        forProposedRange: NSRange(location: index - 1, length: 0), granularity: .selectByWord)
      range = NSRange(location: previous.location, length: NSMaxRange(range) - previous.location)
    }
    return range
  }
}
