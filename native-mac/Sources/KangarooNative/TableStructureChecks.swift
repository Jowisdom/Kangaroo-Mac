import AppKit
import KangarooCore

extension NativeApp {
  func tableStructureChecks() throws {
    guard let session = current else { throw BundleFailure("Missing table structure session") }
    let original = session.document
    defer {
      formatPopover?.close()
      session.document = original
      session.undo.removeAllActions()
      render()
    }
    func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try condition() else { throw BundleFailure("Native table structure: " + label) }
    }
    func canonical(_ value: JSONValue) -> JSONValue {
      switch value {
      case .object(let dictionary):
        return .object(
          dictionary.filter { $0.key != "content" || $0.value != .array([]) }.mapValues(canonical))
      case .array(let array): return .array(array.map(canonical))
      default: return value
      }
    }
    let fixture =
      ProcessInfo.processInfo.environment["KANGAROO_NATIVE_TABLE_STRUCTURE_FIXTURE"]
      ?? "/private/tmp/kangaroo-native-table-structure-cases.json"
    let cases = try JSONDecoder().decode(
      JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: fixture))
    ).array
    try check(!cases.isEmpty, "original command fixtures are present")
    for (index, test) in cases.enumerated() {
      formatPopover?.close()
      let input = test["input"]
      let expected = test["expected"]
      session.document = input["document"]
      session.undo.removeAllActions()
      render()
      restoreSelection(try editorSelection(input["selection"], in: session.document))
      try check(modelSelection() == input["selection"], "case \(index) restores initial selection")
      let before = session.document
      let beforeSelection = modelSelection()
      let action = input["action"].string
      let available = test["available"] == .null ? expected["accepted"].bool : test["available"].bool
      try check(
        canPerformTableStructureCommand(action) == available,
        "case \(index) command validation")
      let trigger = formatButtons["table"]!
      trigger.performClick(nil)
      guard let panel = tablePanel, panel.isCurrent, let button = panel.buttons[action] else {
        throw BundleFailure("Missing structure action \(action), case \(index)"
          + " (enabled \(trigger.isEnabled), visible \(trigger.visibleRect), expanded \(trigger.panelExpanded),"
          + " mode \(tablePanel?.mode ?? "none"), focus \(focused?.nodePath ?? []), selection \(String(describing: modelSelection())))")
      }
      try check(button.isEnabled == available, "case \(index) toolbar validation")
      button.performClick(nil)
      try check(
        canonical(session.document) == canonical(expected["document"]),
        "case \(index) command document")
      try check(modelSelection() == expected["selection"], "case \(index) command selection")
      panel.dismiss()
      if canonical(before) != canonical(session.document) {
        let after = session.document
        let afterSelection = modelSelection()
        session.undo.undo()
        try check(
          session.document == before && modelSelection() == beforeSelection,
          "case \(index) undo restores source and direction")
        session.undo.redo()
        try check(
          session.document == after && modelSelection() == afterSelection,
          "case \(index) redo restores result and direction")
      } else {
        try check(!session.undo.canUndo, "case \(index) disabled action has no history")
      }
    }
    print(
      "PASS \(cases.count) native table structure toolbar cases: original documents/selections, nested spans, limits, directed rectangles, node focus, undo and redo."
    )
  }
}
