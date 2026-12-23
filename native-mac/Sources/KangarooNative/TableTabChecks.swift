import AppKit
import KangarooCore

extension NativeApp {
  func tableTabChecks() throws {
    guard let session = current else { throw BundleFailure("Missing table Tab session") }
    let original = session.document
    defer {
      formatPopover?.close()
      session.document = original
      session.undo.removeAllActions()
      render()
    }
    func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try condition() else { throw BundleFailure("Native table Tab: " + label) }
    }
    func canonical(_ value: JSONValue) -> JSONValue {
      switch value {
      case .object(let object): return .object(object.filter { $0.key != "content" || $0.value != .array([]) }.mapValues(canonical))
      case .array(let array): return .array(array.map(canonical))
      default: return value
      }
    }
    let fixture = ProcessInfo.processInfo.environment["KANGAROO_NATIVE_TABLE_TAB_FIXTURE"] ?? "/private/tmp/kangaroo-native-table-tab-cases.json"
    let cases = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: fixture))).array
    try check(!cases.isEmpty, "original keymap samples present")
    for (index, test) in cases.enumerated() {
      let input = test["input"], expected = test["expected"]
      session.document = input["document"]
      session.undo.removeAllActions()
      render()
      restoreSelection(try editorSelection(input["selection"], in: session.document))
      try check(modelSelection() == input["selection"], "case \(index) initial selection")
      let before = session.document, selected = modelSelection()
      let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
        modifierFlags: input["backward"].bool ? [.shift] : [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: input["backward"].bool ? "\u{19}" : "\t",
        charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
      window.sendEvent(event)
      try check(canonical(session.document) == canonical(expected["document"]), "case \(index) document")
      try check(modelSelection() == expected["selection"], "case \(index) directed text/cell/node selection: \(String(describing: modelSelection())) expected \(expected["selection"])")
      if !expected["accepted"].bool {
        let responder = window.firstResponder as? NSView
        if input["backward"].bool {
          try check(responder == nil || !responder!.isDescendant(of: editorScroll), "case \(index) backward focus leaves editor")
        } else { try check(responder === tableResizeHandles.first, "case \(index) forward focus reaches table resize handle") }
      }
      if canonical(before) != canonical(session.document) {
        let after = session.document, afterSelection = modelSelection()
        session.undo.undo()
        try check(session.document == before && modelSelection() == selected, "case \(index) one undo")
        session.undo.redo()
        try check(session.document == after && modelSelection() == afterSelection, "case \(index) redo selection")
      } else { try check(!session.undo.canUndo, "case \(index) navigation does not create history") }
    }
    // Actual focused resize controls preserve selection and support fine/coarse keyboard steps.
    if let capped = cases.first(where: { $0["limit"].string == "plain" && !$0["input"]["backward"].bool }) {
      session.document = capped["input"]["document"]; session.undo.removeAllActions(); render()
      restoreSelection(try editorSelection(capped["input"]["selection"], in: session.document))
      _ = performTableTab(backward: false)
      let before = session.document, selected = modelSelection()
      let initial = tableViews[[0]]!.widths.map { Int($0.rounded()) }
      for (code, shift, delta) in [(UInt16(124), false, 10), (UInt16(123), true, -1)] {
        let widths = tableViews[[0]]!.widths.map { Int($0.rounded()) }
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [],
          timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: code == 124 ? "\u{F703}" : "\u{F702}",
          charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
        window.sendEvent(event)
        try check(try TableLayout.storedWidths(session.document.children[0]) == TableLayout.resized(widths, boundary: 0, delta: delta), "focused handle keyboard width")
        try check(modelSelection() == selected && window.firstResponder === tableResizeHandles.first, "resize retains selection and handle focus")
      }
      try check(try TableLayout.storedWidths(session.document.children[0]) == [initial[0] + 9], "coarse and fine resize steps")
      session.undo.undo(); session.undo.undo()
      try check(session.document == before && modelSelection() == selected, "keyboard resize undo")
      window.makeFirstResponder(tableResizeHandles.first)
      let backtab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\u{19}", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
      window.sendEvent(backtab)
      try check(window.firstResponder === focused && modelSelection() == selected, "Shift-Tab returns from first handle to text")
    }
    // Subsequent typing replaces the selected destination cell, and one undo restores it.
    guard let example = cases.first(where: { $0["fixtureIndex"].int == 0 && !$0["input"]["backward"].bool && $0["expected"]["accepted"].bool }) else { throw BundleFailure("Missing Tab typing sample") }
    session.document = example["input"]["document"]
    session.undo.removeAllActions(); render()
    restoreSelection(try editorSelection(example["input"]["selection"], in: session.document))
    _ = performTableTab(backward: false)
    let beforeTyping = session.document, destination = modelSelection()
    focused!.insertText("替换下一格", replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(session.document != beforeTyping, "typing replaces selected destination")
    session.undo.undo()
    try check(session.document == beforeTyping && modelSelection() == destination, "typing undo restores Tab selection")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-table-tab.png")
    print("PASS \(cases.count) native Tab/Shift-Tab key events: original documents/selections, cell rectangles, spans, lists, node focus, limits, table resize focus, undo/redo and replacement typing.")
  }
}
