import AppKit
import KangarooCore

extension NativeApp {
  func blockFormulaChecks() throws {
    guard let session = current else { throw BundleFailure("Missing formula test document") }
    let original = session.document, caret = selection(), autosaving = automaticSavingEnabled
    let board = NSPasteboard.withUniqueName()
    automaticSavingEnabled = false
    cancelAutomaticSaveTimer()
    defer {
      mathEditor?.close()
      board.releaseGlobally()
      session.document = original
      session.undo.removeAllActions()
      automaticSavingEnabled = autosaving
      render()
      restoreSelection(caret)
    }
    let formula: JSONValue = .object(["type": .string("kangarooBlockMath"), "attrs": .object([
      "latex": .string("x^2"), "delimiter": .string("dollar"), "future": .number(7),
    ])])
    let blocks: [JSONValue] = [.paragraph("before"), formula, .paragraph("after")]
    func load(_ content: [JSONValue]) {
      session.document = .object(["type": .string("doc"), "content": .array(content)])
      session.undo.removeAllActions()
      render()
      window.contentView?.layoutSubtreeIfNeeded()
    }
    func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
      guard try value() else { throw BundleFailure("Block formula: " + message) }
    }
    func focus(_ path: [Int], _ offset: Int) {
      restoreSelection(EditorSelection(path: path, range: NSRange(location: offset, length: 0)))
    }
    func key(_ code: UInt16, _ text: String, modifiers: NSEvent.ModifierFlags = []) throws {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
        isARepeat: false, keyCode: code) else { throw BundleFailure("Could not create formula key event") }
      NSApp.sendEvent(event)
      window.contentView?.layoutSubtreeIfNeeded()
    }
    let picture: JSONValue = .object(["type": .string("image"),
      "attrs": .object(["src": .string("https://example.invalid/preview.png")])])
    load([picture, picture])
    selectMedia([1])
    try key(123, "\u{f702}")
    try check(formulaGap == FormulaGap(path: [1], after: false), "gap between images")
    try key(123, "\u{f702}")
    try check(selectedMediaPath == [0], "left exits gap into preceding image")
    try key(124, "\u{f703}")
    try check(focused?.nodePath == [1] && session.document.children == [picture, .paragraph(), picture, .paragraph()],
      "Right inserts between adjacent cards")
    session.undo.undo()
    try check(selectedMediaPath == [0] && session.document.children == [picture, picture, .paragraph()],
      "adjacent card insertion undoes in one step")
    selectMedia([1])
    try key(124, "\u{f703}")
    try check(focused?.nodePath == [2] && session.document.children.count == 3, "Right reuses trailing paragraph")
    load(blocks)
    focus([0], 6)
    try key(124, "\u{f703}")
    try check(selectedMediaPath == [1] && (window.firstResponder as? NativeMediaCard)?.kind == "math", "Right selects the whole formula")
    try key(124, "\u{f703}")
    try check(focused?.nodePath == [2] && focused?.selectedRange().location == 0, "Right exits formula at the following paragraph")
    try key(123, "\u{f702}")
    try check(selectedMediaPath == [1], "Left from the following paragraph returns to the formula")
    try key(123, "\u{f702}")
    try check(focused?.nodePath == [0] && focused?.selectedRange().location == 6, "Left exits formula at the preceding paragraph's end")
    try key(125, "\u{f701}")
    try check(selectedMediaPath == [1], "Down selects the next formula")
    try key(125, "\u{f701}")
    try check(focused?.nodePath == [2] && focused?.selectedRange().location == 0, "Down enters the following paragraph")
    try key(126, "\u{f700}")
    try check(selectedMediaPath == [1], "Up selects the preceding formula")
    try key(126, "\u{f700}")
    try check(focused?.nodePath == [0] && focused?.selectedRange().location == 6, "Up enters the preceding paragraph")
    selectMedia([1])
    try key(124, "\u{f703}", modifiers: .shift)
    try check(focused?.nodePath == [2] && focused?.selectedRange() == NSRange(location: 0, length: 0)
      && documentSelection == nil, "Shift-Right collapses a formula selection into the next paragraph")
    selectMedia([1])
    try key(123, "\u{f702}", modifiers: .shift)
    try check(focused?.nodePath == [0] && focused?.selectedRange() == NSRange(location: 6, length: 0)
      && documentSelection == nil, "Shift-Left collapses a formula selection into the preceding paragraph")

    let hardBreak: JSONValue = .object(["type": .string("hardBreak")])
    func lines(_ parts: [String]) -> JSONValue {
      .object(["type": .string("paragraph"), "content": .array(parts.enumerated().flatMap { index, part in
        index == 0 ? [.text(part)] : [hardBreak, .text(part)]
      })])
    }
    load([lines(["one", "two", "three"]), formula, lines(["aaa", "bbb", "ccc"])])
    let start = try DocumentModel.position(in: session.document, path: [0], offset: 13)
    let firstLineEnd = try DocumentModel.position(in: session.document, path: [2], offset: 3)
    selectMedia([1])
    try key(125, "\u{f701}", modifiers: .shift)
    try check(documentSelection == DocumentSelection(anchor: start, head: firstLineEnd),
      "Shift-Down selects from the preceding paragraph end through the first visual line of the next paragraph")
    selectMedia([1])
    try key(126, "\u{f700}", modifiers: .shift)
    try check(documentSelection == nil && focused?.nodePath == [0] && focused?.selectedRange().location == 13,
      "Shift-Up collapses the formula selection to the preceding visual line end")
    load(blocks)

    selectMedia([1])
    try check(copyDocumentSelection(to: board) && board.string(forType: .string) == "$$\nx^2\n$$\n", "clipboard keeps formula delimiters and the final newline")
    let html = board.string(forType: .html) ?? ""
    try check(["data-kangaroo-math=\"block\"", "data-latex=\"x^2\"", "data-delimiter=\"dollar\""].allSatisfy(html.contains), "HTML clipboard keeps the formula attributes")
    guard let data = board.data(forType: Self.richClipboardType) else { throw BundleFailure("Missing formula clipboard payload") }
    let copied = try JSONDecoder().decode(RichClipboard.self, from: data)
    try check(copied.slice.content == [formula] && copied.assets?.isEmpty == true, "formula copies LaTeX and metadata without attachment assets")
    try key(36, "\r")
    try check(session.document.children == [.paragraph("before"), formula, .paragraph(), .paragraph("after")]
      && focused?.nodePath == [2] && focused?.selectedRange().location == 0, "Return adds an editable paragraph below the selected formula")
    session.undo.undo()
    try check(session.document.children == blocks && selectedMediaPath == [1], "undo restores formula selection")
    try key(7, "x")
    try check(session.document.children == [.paragraph("before"), .paragraph("x"), .paragraph("after")], "typing replaces the selected formula with text")
    session.undo.undo()
    try check(session.document.children == blocks && selectedMediaPath == [1], "undo typing restores the formula, metadata and selection")
    try key(51, "\u{7f}")
    try check(session.document.children == [.paragraph("before"), .paragraph("after")]
      && focused?.nodePath == [1] && focused?.selectedRange().location == 0, "Backspace deletes the selected formula and enters the following paragraph")
    session.undo.undo()
    try check(selectedMediaPath == [1] && copyDocumentSelection(to: board, cut: true)
      && session.document.children == [.paragraph("before"), .paragraph("after")]
      && focused?.nodePath == [1] && focused?.selectedRange().location == 0, "cut removes the formula and enters the following paragraph")
    session.undo.undo()
    try check(selectedMediaPath == [1] && session.document.children == blocks, "cut undo restores the whole formula")
    try key(49, " ")
    try check(session.document.children == [.paragraph("before"), .paragraph(" "), .paragraph("after")], "Space replaces a selected formula with a literal space")
    session.undo.undo()
    focus([2], 0)
    try key(51, "\u{7f}")
    try check(session.document.children == [.paragraph("before"), .paragraph("after")]
      && focused?.nodePath == [1] && focused?.selectedRange().location == 0, "Backspace from the next paragraph keeps the text caret")
    session.undo.undo()
    focus([0], 6)
    try key(117, "\u{f728}")
    try check(session.document.children == [.paragraph("before"), .paragraph("after")]
      && focused?.nodePath == [0] && focused?.selectedRange().location == 6, "Forward Delete from the preceding paragraph keeps the text caret")

    load([.paragraph("before"), formula])
    try check(session.document.children == [.paragraph("before"), formula, .paragraph()], "a terminal formula has a root paragraph after it")
    selectMedia([1])
    try key(36, "\r")
    try check(session.document.children == [.paragraph("before"), formula, .paragraph(), .paragraph()]
      && focused?.nodePath == [2], "Return inserts a new paragraph before the existing trailing paragraph")
    session.undo.undo()
    try key(117, "\u{f728}")
    try check(session.document.children == [.paragraph("before"), .paragraph()]
      && focused?.nodePath == [1] && focused?.selectedRange().location == 0, "Forward Delete enters the terminal paragraph")

    let consecutive: [JSONValue] = [formula, formula, .paragraph()]
    load(consecutive)
    selectMedia([0])
    try key(124, "\u{f703}", modifiers: .shift)
    try check(selectedMediaPath == [1] && formulaGap == nil, "Shift-Right selects the next formula without entering the gap")
    selectMedia([0])
    try key(123, "\u{f702}")
    try check(formulaGap == FormulaGap(path: [0], after: false), "Left reaches the gap before the first formula")
    try key(51, "\u{7f}")
    try check(formulaGap == FormulaGap(path: [0], after: false) && session.document.children == consecutive, "Backspace at the leading gap leaves it in place")
    try key(117, "\u{f728}")
    try check(selectedMediaPath == [0] && session.document.children == consecutive, "Forward Delete at the leading gap selects the formula")
    try key(124, "\u{f703}")
    try check(formulaGap == FormulaGap(path: [0], after: true), "Right reaches the gap between formulas")
    try key(117, "\u{f728}")
    try check(selectedMediaPath == [1] && session.document.children == consecutive, "Forward Delete in the gap only selects the right formula")
    try key(126, "\u{f700}")
    try check(formulaGap == FormulaGap(path: [1], after: false), "Up reaches the gap between formulas from the second one")
    try key(51, "\u{7f}")
    try check(selectedMediaPath == [0] && session.document.children == consecutive, "Backspace in the gap only selects the left formula")
    try key(125, "\u{f701}")
    try key(36, "\r")
    try check(session.document.children == [formula, .paragraph(), formula, .paragraph()]
      && focused?.nodePath == [1], "Return in the gap inserts an independent paragraph")
    session.undo.undo()
    try check(formulaGap == FormulaGap(path: [0], after: true), "undo restores the gap cursor")
    try key(49, " ")
    try check(session.document.children == [formula, .paragraph(" "), formula, .paragraph()]
      && focused?.nodePath == [1], "Space in the gap preserves both formulas")

    func container(_ type: String, _ children: [JSONValue]) -> JSONValue {
      .object(["type": .string(type), "content": .array(children)])
    }
    let cellTable = container("table", [container("tableRow", [
      container("tableCell", [formula]), container("tableCell", [.paragraph("next cell")]),
    ])])
    let firstCell = [0, 0, 0]
    let firstFormula = firstCell + [0]
    load([cellTable])
    try check(session.document.children == [cellTable, .paragraph()], "a terminal table with a formula has a root trailing paragraph")
    selectMedia(firstFormula)
    try key(124, "\u{f703}")
    try check(formulaGap == FormulaGap(path: firstFormula, after: true), "Right reaches the gap at the end of the cell")
    try key(117, "\u{f728}")
    try check(formulaGap == FormulaGap(path: firstFormula, after: true) && session.document.children == [cellTable, .paragraph()],
      "Forward Delete at the cell's ending gap leaves the next cell intact")
    try key(124, "\u{f703}")
    try check(focused?.nodePath == [0, 0, 1, 0] && focused?.selectedRange().location == 0, "Right from the cell's ending gap enters the next cell")
    selectMedia(firstFormula)
    try key(125, "\u{f701}")
    try key(36, "\r")
    try check(session.document.node(at: firstCell).children == [formula, .paragraph()]
      && focused?.nodePath == firstCell + [1], "Return at the cell's ending gap inserts a paragraph inside the cell")
    session.undo.undo()
    selectMedia(firstFormula)
    try key(126, "\u{f700}")
    try check(formulaGap == FormulaGap(path: firstFormula, after: false), "Up reaches the gap at the start of the cell")
    try key(51, "\u{7f}")
    try check(formulaGap == FormulaGap(path: firstFormula, after: false), "Backspace at the cell's starting gap leaves it in place")
    try key(123, "\u{f702}")
    try check(formulaGap?.container == [0] && activeDocumentRange()?.anchor == 0, "Left from the first cell reaches the gap before the table")
    try key(117, "\u{f728}")
    try check(selectedTableCells?.rows == 0...0 && selectedTableCells?.columns == 0...1, "Forward Delete before the table selects its first row")
    selectMedia(firstFormula)
    try key(123, "\u{f702}")
    try key(49, " ")
    try check(session.document.node(at: firstCell).children == [.paragraph(" "), formula]
      && focused?.nodePath == firstFormula, "Space in the cell's starting gap leaves the formula in place")
    session.undo.undo()
    selectMedia(firstFormula)
    try key(117, "\u{f728}")
    try check(session.document.node(at: firstCell).children == [.paragraph()]
      && focused?.nodePath == firstFormula && focused?.selectedRange().location == 0, "deleting a cell's only formula leaves a paragraph and caret in the same cell")

    let quote = container("blockquote", [formula, .paragraph("quoted")])
    load([quote])
    selectMedia([0, 0])
    try key(123, "\u{f702}")
    try check(formulaGap == FormulaGap(path: [0, 0], after: false), "a quote at the document start has a leading gap before its formula")
    try key(126, "\u{f700}")
    try check(formulaGap?.container == [0] && activeDocumentRange()?.anchor == 0, "Up reaches the gap outside the quote")
    try key(117, "\u{f728}")
    try check(documentSelection == DocumentSelection(anchor: 0, head: DocumentModel.nodeSize(quote))
      && session.document.children == [quote, .paragraph()], "Forward Delete at the gap outside the quote selects the whole quote")
    selectMedia([0, 0])
    try key(123, "\u{f702}")
    try key(123, "\u{f702}")
    try key(125, "\u{f701}")
    try check(formulaGap == FormulaGap(path: [0, 0], after: false), "Down from the root gap reenters the quote")
    load([.paragraph("outside"), quote])
    selectMedia([1, 0])
    try key(123, "\u{f702}")
    try check(formulaGap == nil && focused?.nodePath == [0] && focused?.selectedRange().location == 7,
      "a preceding paragraph opens the edge of the quote and receives the caret")
    let rule = container("horizontalRule", [])
    load([container("blockquote", [.paragraph("quoted"), formula]), rule, .paragraph()])
    selectMedia([0, 1])
    try key(124, "\u{f703}")
    try check(formulaGap == FormulaGap(path: [0, 1], after: true), "a rule after the quote closes its trailing formula edge")
    try key(117, "\u{f728}")
    try check(formulaGap == FormulaGap(path: [0, 1], after: true), "Forward Delete stays at the ending gap inside the quote")
    try key(124, "\u{f703}")
    try check(formulaGap == FormulaGap(path: [0, 1], after: true, container: [0]), "Right continues to the gap outside the quote")

    load([formula, quote])
    selectMedia([0])
    try key(124, "\u{f703}")
    try check(formulaGap == FormulaGap(path: [0], after: true), "Right reaches the gap before the adjacent quote")
    try key(117, "\u{f728}")
    try check(activeDocumentRange() == DocumentSelection(anchor: 1, head: 1 + DocumentModel.nodeSize(quote))
      && session.document.children == [formula, quote, .paragraph()], "Forward Delete selects the adjacent quote as a whole")
    selectMedia([0])
    try key(124, "\u{f703}")
    try key(124, "\u{f703}")
    try check(formulaGap == FormulaGap(path: [1, 0], after: false), "Right enters the gap inside the adjacent quote")
    try key(124, "\u{f703}")
    try check(selectedMediaPath == [1, 0], "Right from the inner quote gap selects its formula")

    load([formula, cellTable])
    selectMedia([0])
    try key(124, "\u{f703}")
    try key(117, "\u{f728}")
    try check(selectedTableCells?.path == [1] && selectedTableCells?.rows == 0...0 && selectedTableCells?.columns == 0...1,
      "Forward Delete from the root gap selects the first row of the adjacent table")
    selectMedia([0])
    try key(124, "\u{f703}")
    try key(124, "\u{f703}")
    try check(formulaGap == FormulaGap(path: [1, 0, 0, 0], after: false), "Right from the root gap enters the first formula's cell gap")

    let priorQuote = container("blockquote", [.paragraph("prior"), formula])
    load([priorQuote, quote])
    selectMedia([1, 0])
    try key(123, "\u{f702}")
    try key(123, "\u{f702}")
    try key(123, "\u{f702}")
    try check(formulaGap == FormulaGap(path: [0, 1], after: true), "Left crosses between adjacent quotes via their inner and outer gaps")

    let initialURL = FileManager.default.temporaryDirectory.appendingPathComponent("formula-" + UUID().uuidString + ".kangaroo")
    defer { try? FileManager.default.removeItem(at: initialURL) }
    let initialStore = try BundleStore.create(at: initialURL)
    try initialStore.save(container("doc", [cellTable]))
    let initialSession = Session(initialStore)
    try check(initialSession.editorSelection?.mediaPath == firstFormula
      && !initialSession.dirty, "opening a document selects a formula at the start of its first cell without marking it dirty")
    try check(EditorSelection.initial(in: container("doc", [priorQuote]))?.path == [0, 0],
      "opening a document with text before a nested formula leaves the formula unselected")

    load(blocks)
    guard let card = mediaViews.first(where: { $0.path == [1] }),
      let click = NSEvent.mouseEvent(with: .leftMouseDown, location: card.convert(NSPoint(x: 4, y: 4), to: nil),
        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
      let doubleClick = NSEvent.mouseEvent(with: .leftMouseDown, location: click.locationInWindow,
        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1)
    else { throw BundleFailure("Missing formula view") }
    card.mouseDown(with: click)
    try check(selectedMediaPath == [1] && mathEditor == nil, "single click selects the formula")
    card.mouseDown(with: doubleClick)
    try check(mathEditor?.source.string == "x^2" && mathEditor?.source.selectedRange() == NSRange(location: 0, length: 3),
      "double click opens the formula editor with the LaTeX source selected")
    mathEditor?.source.string = "x^3"
    mathEditor?.save()
    try check(session.document.node(at: [1])["attrs"]["latex"].string == "x^3"
      && session.document.node(at: [1])["attrs"]["future"] == .number(7)
      && selectedMediaPath == [1], "saving a double-click edit leaves the formula selected and preserves metadata")
    session.undo.undo()
    try check(session.document.children == blocks && selectedMediaPath == [1], "undo after editing restores the previous formula and its selection")
    print("PASS block formula selection: arrows, gap cursor, mouse and edit, Return, Backspace, Forward Delete, cut, clipboard and undo.")
  }
}
