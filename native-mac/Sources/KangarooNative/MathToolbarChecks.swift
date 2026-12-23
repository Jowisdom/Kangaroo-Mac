import AppKit
import KangarooCore

extension NativeApp {
  func mathToolbarChecks() throws {
    guard let session = current else { throw BundleFailure("Missing formula toolbar fixture") }
    let original = session.document, caret = selection(), autosave = automaticSavingEnabled
    automaticSavingEnabled = false
    cancelAutomaticSaveTimer()
    defer {
      mathEditor?.close()
      session.document = original
      session.undo.removeAllActions()
      automaticSavingEnabled = autosave
      render()
      restoreSelection(caret)
    }
    func check(_ condition: @autoclosure () -> Bool, _ explanation: String) throws {
      guard condition() else { throw BundleFailure("Formula toolbar: " + explanation) }
    }
    func load(_ nodes: [JSONValue]) {
      session.document = .object(["type": .string("doc"), "content": .array(nodes)])
      session.undo.removeAllActions()
      render()
    }
    func focus(_ path: [Int], _ offset: Int, _ length: Int = 0) {
      restoreSelection(EditorSelection(path: path, range: .init(location: offset, length: length)))
    }
    guard let inline = formatButtons["inline-math"], let block = formatButtons["block-math"]
    else { throw BundleFailure("Missing formula buttons") }
    let previousSessions = sessions, previousIndex = activeIndex
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    do {
      defer { sessions = previousSessions; activeIndex = previousIndex; render() }
      for heading in [false, true] {
        let url = root.appendingPathComponent((heading ? "heading" : "paragraph") + ".kangaroo")
        let store = try BundleStore.create(at: url)
        var node = JSONValue.paragraph("source")
        if heading { node["type"] = .string("heading"); node["attrs"] = .object(["level": .number(1)]) }
        try store.save(.object(["type": .string("doc"), "content": .array([node])]))
        open(url)
        try check(focused?.nodePath == [0] && inline.isEnabled && block.isEnabled == !heading,
          "opening an existing file immediately enables the correct formula commands")
        inline.performClick(nil)
        try check(mathEditor?.block == false, "formula button works before clicking the opened document")
        mathEditor?.cancel()
      }
    }
    load([.paragraph("beforeXYZafter")])
    focus([0], 6, 3)
    inline.performClick(nil)
    try check(inlineMathSelected && inline.state == .on && session.document.node(at: [0, 1])["attrs"]["latex"].string == "XYZ",
      "inline button converts and selects only the source")
    inline.performClick(nil)
    try check(!inlineMathSelected && session.document.children == [.paragraph("beforeXYZafter")] && focused?.selectedRange().length == 3,
      "toggling the selected inline formula restores selected source")
    session.undo.undo()
    try check(inlineMathSelected && inline.state == .on, "undo restores the inline node selection")
    focus([0], 6)
    focused?.moveRight(nil)
    try check(inlineMathSelected, "Right enters the inline formula")
    focused?.moveRight(nil)
    try check(!inlineMathSelected && focused?.selectedRange().location == 7, "Right leaves the node selection")
    focus([0], 6, 1)
    inline.performClick(nil)
    try check(!inlineMathSelected && inline.state == .off && session.document.node(at: [0, 1]).type == "kangarooInlineMath",
      "a one-character text selection of an atom does not toggle the node")

    load([.paragraph("alpha"), .paragraph("bravo")])
    applyDocumentSelection(.init(anchor: 10, head: 3))
    try check(!inline.isEnabled && block.isEnabled, "multi-paragraph selection enables the block command")
    block.performClick(nil)
    try check(selectedMediaPath == [0] && block.state == .on && session.document.node(at: [0])["attrs"]["latex"].string == "alpha\nbravo",
      "block button converts complete paragraphs and selects the new formula")
    session.undo.undo()
    try check(activeDocumentRange() == .init(anchor: 10, head: 3), "undo preserves reversed selection")
    session.undo.redo()
    block.performClick(nil)
    try check(session.document.children == [.paragraph("alpha"), .paragraph("bravo"), .paragraph()]
      && activeDocumentRange() == .init(anchor: 1, head: 13), "block formula restores source paragraphs and selection")

    load([.paragraph()])
    focus([0], 0)
    inline.performClick(nil)
    try check(mathEditor?.block == false, "inline button opens the inline editor in an empty paragraph")
    mathEditor?.cancel()
    block.performClick(nil)
    try check(mathEditor?.block == true, "block button opens the block editor in an empty paragraph")
    mathEditor?.cancel()
    print("PASS native formula toolbar: separate controls, conversion, node and text selections, undo, redo and empty paragraph insertion.")
  }
}
