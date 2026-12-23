import AppKit
import KangarooCore

extension NativeApp {
  func linkEditorChecks() throws {
    let previous = sessions
    let previousIndex = activeIndex
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "native-links-" + UUID().uuidString)
    let store = try BundleStore.create(at: root.appendingPathComponent("links.kangaroo"))
    let session = Session(store)
    sessions = [session]
    activeIndex = 0
    defer {
      pendingComposition = nil
      sessions = previous
      activeIndex = previousIndex
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
      guard try condition() else { throw BundleFailure("Editable links: " + message) }
    }
    func load(_ block: JSONValue) {
      session.document = .object([
        "type": .string("doc"), "future": .bool(true), "content": .array([block]),
      ])
      session.undo.removeAllActions()
      render()
    }
    func select(_ location: Int, _ length: Int = 0) {
      restoreSelection(
        EditorSelection(path: [0], range: NSRange(location: location, length: length)))
    }
    func link(_ node: JSONValue) -> JSONValue {
      node["marks"].array.first { $0.type == "link" } ?? .null
    }
    func marked(_ text: String, bold: Bool = false) -> JSONValue {
      var node = JSONValue.text(text)
      node["future"] = .number(7)
      node["marks"] = .array(
        [
          .object([
            "type": .string("link"),
            "attrs": .object([
              "href": .string("https://old"), "title": .string("标题"), "future": .bool(true),
            ]),
          ])
        ] + (bold ? [.object(["type": .string("bold")])] : []))
      return node
    }
    let block: JSONValue = .object([
      "type": .string("paragraph"),
      "content": .array([marked("[中", bold: true), marked("文\\] 👩🏽‍💻](https://old \"标题\")")]),
    ])
    load(block)
    select(2)
    let before = session.document
    let context = linkContext()!
    try check(
      context.label == "中文] 👩🏽‍💻" && context.href == "https://old",
      "panel shows label rather than source")
    try commitLink(
      label: context.label, href: "https://new/path", context: context, session: session,
      before: selection())
    let updated = session.document
    try check(
      DocumentModel.plainText(updated.children) == "[中文\\] 👩🏽‍💻](https://new/path \"标题\")",
      "source and URL update together")
    try check(
      updated.node(at: [0]).children.allSatisfy {
        link($0)["attrs"]["href"].string == "https://new/path" && link($0)["attrs"]["future"].bool
          && $0["future"].int == 7
      }, "split run and link metadata retained")
    try check(
      updated.node(at: [0, 0])["marks"].array.contains { $0.type == "bold" },
      "label formatting retained")
    session.undo.undo()
    try check(
      session.document == before && focused?.selectedRange().location == 2,
      "address update one undo with caret")
    session.undo.redo()
    select(2)
    try commitLink(
      label: linkContext()!.label, href: "", context: linkContext()!, session: session,
      before: selection(), remove: true)
    try check(
      DocumentModel.plainText(session.document.children) == "中文] 👩🏽‍💻",
      "unlink removes source punctuation and unescapes label")
    try check(
      session.document.node(at: [0]).children.allSatisfy {
        link($0) == .null && $0["future"].int == 7
      }, "unlink retains unknown metadata")
    try check(
      session.document.node(at: [0, 0])["marks"].array.contains { $0.type == "bold" },
      "unlink keeps split formatting")
    session.undo.undo()
    try check(session.document == updated, "unlink undo exact")

    load(.paragraph("前 "))
    select(2)
    let source = "[中文 👩🏽‍💻](https://old)"
    focused!.insertText(source, replacementRange: focused!.selectedRange())
    try check(
      link(session.document.node(at: [0]).children.last!)["attrs"]["href"].string == "https://old",
      "typed source recognized")
    let recognized = session.document
    // A pause starts the separate edit whose Undo should preserve the recognized link.
    RunLoop.current.run(until: Date().addingTimeInterval(0.6))
    focused!.insertText(" 后", replacementRange: focused!.selectedRange())
    try check(
      link(session.document.node(at: [0]).children.last!) == .null,
      "typing at end does not extend link")
    try check(
      session.document.node(at: [0]).children.contains {
        link($0)["attrs"]["href"].string == "https://old"
      }, "typing outside keeps previous link")
    session.undo.undo()
    try check(session.document == recognized, "outside typing undo")
    select(2)
    focused!.insertText("外", replacementRange: focused!.selectedRange())
    try check(
      session.document.node(at: [0]).children.first?["text"].string == "前 外"
        && link(session.document.node(at: [0]).children.first!) == .null,
      "typing before link does not extend link")
    session.undo.undo()
    let addressRange = (focused!.string as NSString).range(of: "https://old")
    select(addressRange.location, addressRange.length)
    focused!.insertText("https://new", replacementRange: focused!.selectedRange())
    try check(
      link(session.document.node(at: [0]).children.last!)["attrs"]["href"].string == "https://new",
      "editing source synchronizes href")
    session.undo.undo()
    try check(session.document == recognized, "source and marks undo together")
    select(2, 1)
    focused!.insertText("", replacementRange: focused!.selectedRange())
    try check(
      session.document.node(at: [0]).children.allSatisfy { link($0) == .null },
      "broken source removes stale link mark")
    session.undo.undo()
    try check(session.document == recognized, "broken source undo")

    select(3, 2)
    focused!.setMarkedText(
      "新名称", selectedRange: NSRange(location: 3, length: 0),
      replacementRange: focused!.selectedRange())
    try check(session.document == recognized, "composition does not save incomplete source")
    focused!.unmarkText()
    try check(
      DocumentModel.plainText(session.document.children).contains("[新名称 👩🏽‍💻]"),
      "composition commits label")
    session.undo.undo()
    try check(session.document == recognized, "composition one undo")
    load(.object(["type": .string("codeBlock"), "content": .array([.text("")])]))
    select(0)
    focused!.insertText(source, replacementRange: focused!.selectedRange())
    try check(
      session.document.node(at: [0]).children.allSatisfy { link($0) == .null },
      "code remains literal")
    load(
      .object([
        "type": .string("taskList"),
        "content": .array([
          .object([
            "type": .string("taskItem"),
            "attrs": .object(["id": .string("link-task"), "headingLevel": .number(3)]),
            "content": .array([.paragraph()]),
          ])
        ]),
      ]))
    restoreSelection(EditorSelection(path: [0, 0, 0], range: NSRange(location: 0, length: 0)))
    let headingFont = focused!.baseFont
    focused!.insertText(source, replacementRange: focused!.selectedRange())
    try check(
      (focused!.attributedString().attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?
        .pointSize == headingFont.pointSize, "link recognition preserves task heading typography")
    load(.paragraph())
    select(0)
    try commitLink(
      label: "A [中文]", href: "attachments/中文 文件.pdf", context: linkContext()!, session: session,
      before: selection())
    try check(
      DocumentModel.plainText(session.document.children)
        == "[A \\[中文\\]](attachments/%E4%B8%AD%E6%96%87%20%E6%96%87%E4%BB%B6.pdf)",
      "new relative link uses original source encoding")
    let sourceNode = session.document.node(at: [0, 0])
    try check(
      link(sourceNode)["attrs"]["href"].string
        == MarkdownLinkSource(sourceNode["text"].string)?.href, "inserted source and mark agree")
    load(.paragraph())
    select(0)
    let pasteboard = NSPasteboard.editorClipboard
    try check(pasteboard.name != NSPasteboard.Name.general, "isolated clipboard for window tests")
    let paste = "[甲](https://one)[乙](https://one)"
    pasteboard.clearContents()
    pasteboard.setString(paste, forType: .string)
    focused!.paste(nil)
    try check(
      session.document.node(at: [0]).children.contains {
        link($0)["attrs"]["href"].string == "https://one"
      }, "plain paste recognizes sources")
    select("[甲](https://one)".utf16.count + 2)
    try check(linkContext()?.label == "乙", "adjacent same-address links have independent context")
    try commitLink(
      label: "第二个", href: "https://two", context: linkContext()!, session: session,
      before: selection())
    try check(
      DocumentModel.plainText(session.document.children) == "[甲](https://one)[第二个](https://two)",
      "editing adjacent source leaves first source intact")
    select(0, "[甲](https://one)".utf16.count)
    focused!.insertText("普通文字", replacementRange: focused!.selectedRange())
    try check(
      link(session.document.node(at: [0]).children.first!) == .null,
      "replacing entire source removes inherited link")
    session.undo.undo()
    load(.paragraph())
    select(0)
    try commitLink(
      label: "A [中文]", href: "https://initial", context: linkContext()!, session: session,
      before: selection())
    try check(
      focused!.attributedString().attribute(.foregroundColor, at: 0, effectiveRange: nil)
        as? NSColor == NativeTheme.color("syntax-link"), "native link uses original theme color")
    try check(
      focused!.linkTextAttributes?[.foregroundColor] == nil,
      "AppKit default blue does not override document colors")
    // Use an external URL for the save fixture so no missing attachment is introduced.
    select(2)
    try commitLink(
      label: linkContext()!.label, href: "https://example.com", context: linkContext()!,
      session: session, before: selection())
    try store.save(session.document)
    try check(
      try BundleStore(url: store.url).originalDocument == session.document,
      "save/reopen preserves full link source")
    try check(
      try String(contentsOf: store.url.appendingPathComponent("text.md"), encoding: .utf8).contains(
        "[A \\[中文\\]](https://example.com)"), "projection contains one link")
    try mediaScreenshot(
      window.contentView!, path: "/private/tmp/kangaroo-native-editable-links.png")
    print(
      "PASS native editable links: source/mark synchronization, split formatting and metadata, boundary typing, IME, undo/redo, code exclusion, menu editing and save/reopen."
    )
  }
}
