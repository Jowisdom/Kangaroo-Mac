import AppKit
import KangarooCore

extension NativeApp {
  /// Runs against the disposable fixture created by compatibility-check.js.
  func editorChecks() throws {
    guard let session = current else { throw BundleFailure("Missing editor session") }
    let original = session.document
    func check(_ condition: @autoclosure () -> Bool, _ label: String) throws {
      guard condition() else { throw BundleFailure("Editor check failed: " + label) }
    }
    defer {
      session.document = original
      session.undo.removeAllActions()
      render()
    }
    guard
      let code = textViews.first(where: {
        session.document.node(at: $0.nodePath).type == "codeBlock"
      })
    else {
      throw BundleFailure("Missing multiline code fixture")
    }
    window.makeFirstResponder(code)
    code.setSelectedRange(NSRange(location: (code.string as NSString).length, length: 0))
    code.insertNewline(nil)
    code.insertText("// native", replacementRange: code.selectedRange())
    let editedCode = session.document.node(at: code.nodePath)
    try check(
      editedCode.children.allSatisfy { $0.type == "text" },
      "code block must contain text, never hardBreak")
    try check(
      editedCode.children.map { $0["text"].string }.joined().hasSuffix("\n// native"),
      "multiline code input preserved")
    try check(editedCode["attrs"]["custom"].string == "preserved", "code metadata")

    // Replace only the in-memory fixture and restore it at the end of these checks.
    session.document = .object([
      "type": .string("doc"), "content": .array([.paragraph("中文 👩🏽‍💻 café"), .paragraph("第二段")]),
    ])
    session.undo.removeAllActions()
    render()
    let before = session.document
    let first = textViews[0]
    window.makeFirstResponder(first)
    let splitOffset = ("中文 👩🏽‍💻" as NSString).length
    first.setSelectedRange(NSRange(location: splitOffset, length: 0))
    first.insertNewline(nil)
    try check(session.document.children.count == 3, "split creates one block")
    try check(focused?.nodePath == [1] && focused?.selectedRange().location == 0, "split caret")
    session.undo.undo()
    try check(session.document == before, "split undo document")
    try check(
      focused?.nodePath == [0] && focused?.selectedRange().location == splitOffset,
      "split undo caret UTF16")
    session.undo.redo()
    try check(
      focused?.nodePath == [1] && focused?.selectedRange().location == 0, "split redo caret")
    focused!.deleteBackward(nil)
    try check(session.document == before, "backspace rejoins Unicode runs")
    try check(focused?.selectedRange().location == splitOffset, "join caret")
    session.undo.undo()
    try check(
      session.document.children.count == 3 && focused?.nodePath == [1],
      "join undo restores second block")
    session.undo.redo()
    let merged = textViews[0]
    window.makeFirstResponder(merged)
    merged.setSelectedRange(NSRange(location: (merged.string as NSString).length, length: 0))
    merged.deleteForward(nil)
    try check(session.document.children.count == 1, "forward delete joins next block")
    session.undo.undo()
    try check(session.document == before, "forward delete undo")
    var boldRun = JSONValue.text("已有加粗")
    boldRun["marks"] = .array([.object(["type": .string("bold")])])
    let mixed: JSONValue = .object([
      "type": .string("paragraph"), "content": .array([boldRun, .text("普通文字")]),
    ])
    session.document = .object(["type": .string("doc"), "content": .array([mixed])])
    session.undo.removeAllActions()
    render()
    let formatting = textViews[0]
    window.makeFirstResponder(formatting)
    formatting.setSelectedRange(
      NSRange(location: 0, length: (formatting.string as NSString).length))
    bold()
    try check(
      session.document.children[0].children.allSatisfy {
        $0["marks"].array.contains(where: { $0.type == "bold" })
      }, "mixed selection uniformly applies bold")
    session.undo.undo()
    try check(session.document.children[0] == mixed, "format undo preserves distinct runs")
    try check(
      focused?.selectedRange().length == (formatting.string as NSString).length,
      "format undo selection")
    session.document = original
    session.undo.removeAllActions()
    render()
    guard
      let task = textViews.first(where: {
        session.document.node(at: Array($0.nodePath.dropLast())).type == "taskItem"
      })
    else { throw BundleFailure("Missing task fixture") }
    let itemPath = Array(task.nodePath.dropLast())
    let listPath = Array(itemPath.dropLast())
    let originalItem = session.document.node(at: itemPath)
    window.makeFirstResponder(task)
    task.setSelectedRange(NSRange(location: (task.string as NSString).length, length: 0))
    task.insertNewline(nil)
    try check(
      session.document.node(at: itemPath) == originalItem,
      "task end preserves schedule and children")
    try check(
      focused?.nodePath == listPath + [itemPath.last! + 1, 0], "task Enter creates sibling")
    focused!.insertText("新任务", replacementRange: focused!.selectedRange())
    let beforeIndent = session.document
    focused!.insertTab(nil)
    try check(focused!.nodePath.count == task.nodePath.count + 2, "Tab nests task")
    focused!.insertBacktab(nil)
    try check(session.document == beforeIndent, "Shift Tab restores task and metadata")
    session.undo.undo()
    session.undo.redo()
    try check(session.document == beforeIndent, "list structure undo redo")
    print(
      "PASS native editor: multiline code, Unicode split/join, forward/backward delete, undo/redo caret, task Enter and Tab/Shift Tab"
    )
  }
}
