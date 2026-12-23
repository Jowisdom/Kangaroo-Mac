import AppKit
import KangarooCore

extension NativeApp {
  func taskCheckboxChecks() throws {
    guard let session = current else { throw BundleFailure("Missing checkbox test document") }
    let original = session.document, saved = selection()
    defer {
      session.document = original
      lastTaskClick = nil
      session.undo.removeAllActions()
      render()
      restoreSelection(saved)
    }
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Checks/Fixtures/TaskCheckbox.json")
    let cases = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: url))
    func check(_ ok: Bool, _ reason: String) throws {
      if !ok { throw BundleFailure("Task checkbox: " + reason) }
    }
    func controls(_ view: NSView) -> [NativeTaskCheckbox] {
      if let control = view as? NativeTaskCheckbox { return [control] }
      return view.subviews.flatMap(controls)
    }
    var completedLegacyDocument: JSONValue?
    for item in cases {
      let before = item["document"], name = item["name"].string
      session.document = before
      session.undo.removeAllActions()
      lastTaskClick = nil
      render()
      restoreSelection(try editorSelection(item["before"], in: before))
      guard let button = controls(blocks).last, let id = button.identifier?.rawValue else { throw BundleFailure("Missing rendered task") }
      let path = id.split(separator: ".").compactMap { Int($0) }
      let start = Date()
      button.performClick(nil)
      if name == "double" { button.performClick(nil) }
      let after = session.document, node = after.node(at: path), stamp = node["attrs"]["completedAt"]
      if node["attrs"]["checked"].bool {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let parsed = formatter.date(from: stamp.string)
        try check(stamp.string.count == 24 && stamp.string.hasSuffix("Z") && parsed.map { $0 >= start.addingTimeInterval(-0.001) && $0 <= Date() } == true,
          name + " UTC timestamp")
      } else { try check(stamp == .null, name + " clears completion") }
      if name == "legacy" { completedLegacyDocument = after }
      var expected = before.node(at: path)
      expected["attrs"]["checked"] = node["attrs"]["checked"]
      expected["attrs"]["completedAt"] = stamp
      var expectedDoc = before
      expectedDoc.replace(at: path, with: expected)
      try check(after == expectedDoc, name + " preserves text, task identity and metadata")
      try check(modelSelection() == item["after"], name + " click focus")
      try check(try Markdown.render(after) == item["markdown"].string + "\n", name + " Markdown")
      session.undo.undo()
      try check(session.document == before && modelSelection() == item["before"] && !session.undo.canUndo, name + " undo")
      session.undo.redo()
      try check(session.document == after && modelSelection() == item["after"], name + " redo")
    }
    func task(_ label: String, nested: [JSONValue] = []) -> JSONValue {
      .object(["type": .string("taskItem"), "attrs": .object(["id": .string(label), "checked": .bool(false), "completedAt": .null]),
        "content": .array([.paragraph(label)] + nested)])
    }
    func list(_ items: [JSONValue]) -> JSONValue { .object(["type": .string("taskList"), "content": .array(items)]) }
    let tree = JSONValue.object(["type": .string("doc"),
      "content": .array([list([task("A", nested: [list([task("I"), task("J")])]), task("B"), task("C")]), .paragraph()])])
    for (first, second, grouped) in [(0, 1, false), (1, 0, false), (0, 2, false), (2, 0, false),
      (1, 2, true), (0, 3, true), (3, 0, true), (0, 4, false)] {
      session.document = tree
      lastTaskClick = nil
      session.undo.removeAllActions()
      render()
      let buttons = controls(blocks)
      buttons[first].performClick(nil)
      let middle = session.document
      buttons[second].performClick(nil)
      session.undo.undo()
      try check(session.document == (grouped ? tree : middle), "nested/sibling undo grouping \(first),\(second)")
      if !grouped { session.undo.undo(); try check(session.document == tree, "separate parent/child history") }
    }
    let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".kangaroo")
    defer { try? FileManager.default.removeItem(at: copy) }
    let store = try BundleStore.create(at: copy)
    guard let completedLegacyDocument else { throw BundleFailure("Missing legacy completion fixture") }
    try store.save(completedLegacyDocument)
    try check(try BundleStore.openCompatible(copy).originalDocument == completedLegacyDocument, "save and reopen")
    let baseline = session.store
    defer { session.store = baseline }
    try Data("external edit".utf8).write(to: copy.appendingPathComponent("text.md"))
    session.store = try BundleStore.openCompatible(copy)
    session.document = session.store.originalDocument
    session.undo.removeAllActions()
    render()
    guard session.store.warning != nil, let readonlyButton = controls(blocks).last else { throw BundleFailure("Missing readonly task") }
    readonlyButton.performClick(nil)
    try check(readonlyButton.state == .on && session.document == completedLegacyDocument && !session.undo.canUndo, "readonly click")
    try check(activeDocumentRange()?.head == 19 && activeDocumentRange()?.anchor == 19, "readonly click focus")
    print("PASS native task checkboxes: UTC timestamps, v3 Markdown and JSON, click focus, grouped undo, redo and save/reopen.")
  }
}
