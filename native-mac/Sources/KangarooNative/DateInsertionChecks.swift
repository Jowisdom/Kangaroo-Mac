import AppKit
import KangarooCore

extension NativeApp {
  func dateInsertionChecks() throws {
    guard let session = current else { throw BundleFailure("Missing date fixture") }
    let original = session.document, before = selection(), autosaving = automaticSavingEnabled
    automaticSavingEnabled = false
    cancelAutomaticSaveTimer()
    defer {
      session.document = original
      session.undo.removeAllActions()
      automaticSavingEnabled = autosaving
      render()
      restoreSelection(before)
    }
    let utc = TimeZone(secondsFromGMT: 0)!
    let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    let date = ISO8601DateFormatter().date(from: "2026-01-02T03:04:00Z")!
    func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
      guard condition() else { throw BundleFailure("Date insertion: " + message) }
    }
    func node(_ type: String, _ children: [JSONValue]) -> JSONValue {
      .object(["type": .string(type), "content": .array(children)])
    }
    func load(_ nodes: [JSONValue]) {
      session.document = node("doc", nodes)
      session.undo.removeAllActions()
      render()
    }
    let paragraphs: [JSONValue] = [.paragraph("abc"), .paragraph("def")]
    load(paragraphs)
    restoreSelection(EditorSelection(path: [0], range: .init(location: 1, length: 1)))
    insertDate(date, timeZone: losAngeles)
    try check(session.document.children == [.paragraph("a2026-01-01c"), .paragraph("def")]
      && focused?.selectedRange() == NSRange(location: 11, length: 0), "local day, text replacement and caret")
    session.undo.undo()
    try check(session.document.children == paragraphs, "undo text insertion")
    applyDocumentSelection(.init(anchor: 7, head: 2))
    insertDate(date, timeZone: utc)
    try check(session.document.children == [.paragraph("a2026-01-02ef")], "reversed cross-block selection")
    let formula: JSONValue = .object(["type": .string("kangarooBlockMath"), "attrs": .object(["latex": .string("a")])])
    load([formula, formula, .paragraph()])
    selectFormulaGap(FormulaGap(path: [0], after: true))
    insertDate(date, timeZone: utc)
    try check(session.document.children == [formula, .paragraph("2026-01-02"), formula, .paragraph()]
      && focused?.nodePath == [1] && focused?.selectedRange().location == 10, "insertion between formulas")
    selectMedia([2])
    insertDate(date, timeZone: utc)
    try check(session.document.node(at: [2]) == .paragraph("2026-01-02") && focused?.nodePath == [2], "formula replaced")
    let table = node("table", [node("tableRow", [node("tableCell", [.paragraph("A")]), node("tableCell", [.paragraph("B")])])])
    load([table, .paragraph()])
    let grid = try TableGrid(table)
    selectTableCells(path: [0], model: grid, anchor: grid.cells[1], head: grid.cells[0])
    insertDate(date, timeZone: utc)
    try check(session.document.node(at: [0, 0, 0, 0]) == .paragraph("2026-01-02")
      && session.document.node(at: [0, 0, 1, 0]) == .paragraph("B")
      && focused?.nodePath == [0, 0, 0, 0], "only the head cell changes")
    session.undo.undo()
    try check(session.document.children.first == table && selectedTableCells?.head?.column == 0, "undo restores reversed cell selection")
    load([.paragraph()])
    restoreSelection(EditorSelection(path: [0], range: .init(location: 0, length: 0)))
    formatButtons["insert-date"]?.performClick(nil)
    try check(formatButtons["insert-date"]?.state == .off, "date is an action, not a sticky toggle")
    let value = session.document.node(at: [0, 0])["text"].string
    try check(value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil, "toolbar click inserts a date")
    print("PASS native date insertion: local Gregorian date, text and cell ranges, formula selection, gaps, undo and toolbar click.")
  }
}
