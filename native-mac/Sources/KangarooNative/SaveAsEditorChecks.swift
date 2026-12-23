import AppKit
import KangarooCore

extension NativeApp {
  func saveAsEditorChecks() throws {
    let previous = sessions
    let previousIndex = activeIndex
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "native-save-as-" + UUID().uuidString)
    let source = try BundleStore.create(at: root.appendingPathComponent("原文.kangaroo"))
    let session = Session(source)
    sessions = [session]
    activeIndex = 0
    defer {
      sessions = previous
      activeIndex = previousIndex
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
      guard try value() else { throw BundleFailure("Save As editor: " + message) }
    }
    session.document = .object([
      "type": .string("doc"), "futureRoot": .bool(true),
      "content": .array([.paragraph("中文 😀 未保存")]),
    ])
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 3, length: 2)))
    let imagePath = "attachments/staged.bin"
    let bytes = Data([0, 255, 13, 10])
    session.stagedAssets[imagePath] = bytes
    var doc = session.document
    doc["content"] = .array(
      doc.children + [
        .object([
          "type": .string("kangarooAttachment"),
          "attrs": .object([
            "href": .string(imagePath), "label": .string("暂存附件"), "id": .string("stable-asset"),
          ]),
        ])
      ])
    change(doc, session: session, rerender: true)
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 3, length: 2)))
    let original = session.document
    let target =
      ProcessInfo.processInfo.environment["KANGAROO_NATIVE_SAVEAS_FIXTURE"].map {
        URL(fileURLWithPath: $0)
      }
      ?? root.appendingPathComponent("另存为.kangaroo")
    try saveCurrentDocumentAs(to: target)
    try check(
      current === session && session.store.url.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path && !session.dirty,
      "active tab adopts saved copy")
    try check(
      session.document.children.dropFirst().map { $0 } == original.children,
      "original body and metadata")
    try check(
      focused?.nodePath == [1] && focused?.selectedRange() == NSRange(location: 3, length: 2),
      "caret follows inserted title")
    try check(
      try Data(contentsOf: target.appendingPathComponent(imagePath)) == bytes,
      "unsaved attachment copied")
    try check(
      try BundleStore(url: source.url).originalDocument == .emptyDocument, "source disk unchanged")
    session.undo.undo()
    try check(
      session.store.url.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path && session.document == original && session.dirty,
      "undo title does not switch file paths")
    session.undo.redo()
    try check(!session.dirty, "redo matches saved copy")
    let saved = session.document
    try saveCurrentDocumentAs(to: target)
    try check(
      session.store.manifest["revision"].int == 1, "same path saves without new revision for no-op")
    let other = Session(try BundleStore.create(at: root.appendingPathComponent("已打开.kangaroo")))
    sessions.append(other)
    do {
      try saveCurrentDocumentAs(
        to: other.store.url, replacing: BundleDestination.inspect(other.store.url))
      throw BundleFailure("Save As editor: overwrote open tab")
    } catch let failure as BundleFailure {
      try check(failure.message.contains("标签页"), "open destination rejected")
    }
    try check(
      session.document == saved && session.store.url.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path, "failed save retains session")
    try check(try BundleStore(url: target).originalDocument == saved, "reopened saved data")
    let menu = NSApp.mainMenu!.items.first { $0.title == "文件" }!.submenu!
    let action = menu.items.first { $0.action == #selector(saveDocumentAs) }!
    try check(
      action.keyEquivalent == "S" && validateMenuItem(action), "native Save As menu and shortcut")
    activeIndex = 1
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    focused!.setMarkedText(
      "输入法", selectedRange: NSRange(location: 3, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    let compositionTarget = root.appendingPathComponent("组合输入.kangaroo")
    try saveCurrentDocumentAs(to: compositionTarget)
    try check(
      current?.document.children[1].children[0]["text"].string == "输入法"
        && pendingComposition == nil,
      "Save As commits marked text before snapshot")
    try check(
      try BundleStore(url: compositionTarget).originalDocument == current?.document,
      "composition saved exactly")
    print(
      "PASS native Save As: active tab, unsaved text/assets, title and selection, source isolation, undo/redo, same-path save, open-tab guard and reopen."
    )
  }
}
