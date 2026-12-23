import AppKit
import KangarooCore

extension NativeApp {
  func toolbarLinkChecks() throws {
    guard let session = current else { throw BundleFailure("Missing toolbar link document") }
    let original = session.document, saved = selection()
    defer {
      formatPopover?.close()
      session.document = original
      session.undo.removeAllActions()
      render()
      restoreSelection(saved)
    }
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Checks/Fixtures/ToolbarLink.json")
    let cases = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: fixture))
    for (index, item) in cases.enumerated() {
      func check(_ value: Bool, _ detail: String) throws {
        if !value { throw BundleFailure("Toolbar link \(index) \(item["kind"].string): \(detail)") }
      }
      let before = item["before"], model = item["selection"]
      session.document = before
      session.undo.removeAllActions()
      render()
      if model.type == "gapcursor" {
        let path = try TableStructureEditing.selectedNodePath(before, at: model["pos"].int - 1)
        selectFormulaGap(FormulaGap(path: path, after: true))
      } else if item["kind"].string == "inlineFormula" {
        let path = try TableStructureEditing.selectedNodePath(before, at: model["anchor"].int)
        let parent = Array(path.dropLast())
        let start = try DocumentModel.position(in: before, path: parent, offset: 0)
        restoreSelection(.init(path: parent, range: .init(location: model["anchor"].int - start, length: 1), inlineMathNode: true))
      } else { restoreSelection(try editorSelection(model, in: before)) }
      formatButtons["link"]?.performClick(nil)
      guard let panel = formatPopover as? ToolbarLinkPanel, panel.isShown else { throw BundleFailure("Missing link panel") }
      try check(panel.label.stringValue == item["label"].string && panel.href.stringValue == item["href"].string, "prefill")
      try check(panel.label.currentEditor() != nil, "initial focus")
      try check(formatButtons["link"]?.state == .off, "action does not retain a selected state")
      if item["inputLabel"] != .null { panel.label.stringValue = item["inputLabel"].string }
      if item["inputHref"] != .null { panel.href.stringValue = item["inputHref"].string }
      panel.submit.performClick(nil)
      try check(session.document == item["after"], "document \(String(decoding: try session.document.encoded(), as: UTF8.self))")
      try check(panel.isShown == (item["open"] == .bool(true)), "panel visibility")
      if panel.isShown { panel.close() }
      try check(formatButtons["link"]?.state == .off && formatButtons["link"]?.panelExpanded == false,
        "closing link editor clears its highlight")
      if item["open"] == .bool(true) { continue }
      try check(modelSelection() == item["result"], "caret \(String(describing: modelSelection()))")
      session.undo.undo()
      try check(session.document == before, "undo document")
      session.undo.redo()
      try check(session.document == item["after"] && modelSelection() == item["result"], "redo")
    }
    // Check which end actually moves on the *next* native key, after restoring a selection.
    session.document = .object(["type": .string("doc"), "content": .array([.paragraph("abcdef")])])
    render()
    func selectCDBackwards() {
      restoreSelection(.init(path: [0], range: .init(location: 4, length: 0)))
      focused?.moveLeftAndModifySelection(nil)
      focused?.moveLeftAndModifySelection(nil)
    }
    func checkMovingHead() throws {
      focused?.moveRightAndModifySelection(nil)
      guard focused?.selectedRange() == NSRange(location: 3, length: 1) else {
        throw BundleFailure("Toolbar link restored the wrong moving end of a reverse selection")
      }
    }
    selectCDBackwards()
    showToolbarLink(formatButtons["link"])
    (formatPopover as? ToolbarLinkPanel)?.cancel()
    try checkMovingHead()
    selectCDBackwards()
    showToolbarLink(formatButtons["link"])
    guard let panel = formatPopover as? ToolbarLinkPanel else { throw BundleFailure("Missing toolbar link") }
    panel.href.stringValue = "doc.md"
    panel.save()
    session.undo.undo()
    try checkMovingHead()
    print("PASS native toolbar link: \(cases.count) v3 creation, prefill, invalid input, table, formula, code and history comparisons.")
  }
}
