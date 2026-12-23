import AppKit
import KangarooCore

extension NativeApp {
  func editorAttachmentCreationChecks(in root: URL) throws {
    func check(_ valid: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try valid() else { throw BundleFailure("Editor creation: " + label) }
    }
    let session = Session(try BundleStore.create(at: root.appendingPathComponent("Create.kangaroo")))
    let initial: JSONValue = .object(["type": .string("doc"),
      "content": .array([.paragraph("左侧右侧"), .paragraph()])])
    session.document = initial
    sessions = [session]
    activeIndex = 0
    render()
    let caret = EditorSelection(path: [0], range: NSRange(location: 2, length: 0))
    restoreSelection(caret)
    window.contentView?.layoutSubtreeIfNeeded()
    guard let canvas = editorScroll.documentView as? EditorCanvasView else { throw BundleFailure("Missing canvas") }
    func blankMenu(_ view: NSView) throws -> NSMenu {
      let point = view.convert(NSPoint(x: view.bounds.maxX - 2, y: view.bounds.midY), to: nil)
      guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1), let menu = view.menu(for: event)
      else { throw BundleFailure("Missing blank menu") }
      menu.update()
      try check(menu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["新建文档", "新建文件夹", "粘贴", "粘贴为副本"]
        && menu.items.allSatisfy { $0.submenu == nil }, "compact blank menu")
      try check(selection() == caret, "right click preserves insertion point")
      return menu
    }
    _ = try blankMenu(textViews[0])
    _ = try blankMenu(textViews[1])
    func perform(_ title: String, name: String?) throws {
      let menu = try blankMenu(canvas)
      guard let item = menu.item(withTitle: title), item.isEnabled else { throw BundleFailure("Missing " + title) }
      menu.performActionForItem(at: menu.index(of: item))
      guard let sheet = window.attachedSheet, let field = sheet.initialFirstResponder as? NSTextField else {
        throw BundleFailure("Missing attachment name field")
      }
      if title == "新建文档" {
        try check(field.stringValue == "未命名.txt"
          && (field.currentEditor() as? NSTextView)?.selectedRange() == NSRange(location: 0, length: 3), "select filename stem only")
      }
      if let name { field.stringValue = name }
      window.endSheet(sheet, returnCode: name == nil ? .alertSecondButtonReturn : .alertFirstButtonReturn)
      RunLoop.current.run(until: Date().addingTimeInterval(0.35))
    }
    try perform("新建文档", name: nil)
    try check(session.document == initial && selection() == caret && !session.undo.canUndo, "cancel is a no-op")
    for (title, input, filename) in [("新建文档", "项目", "项目.txt"), ("新建文档", "会议 #1.md", "会议 #1.md"),
      ("新建文件夹", "项目", "项目")] {
      try perform(title, name: input)
      let file = session.store.url.appendingPathComponent("attachments/" + filename)
      let nodes = session.document.children
      try check(nodes.count >= 3 && DocumentModel.plainText([nodes[0]]) == "左侧"
        && nodes[1]["attrs"]["label"].string == filename && DocumentModel.plainText(Array(nodes.dropFirst(2))).contains("右侧"),
        "insert inside paragraph without replacing adjacent text")
      try check(mediaViews.first?.url?.path == file.path && focused != nil, "card and caret")
      if title == "新建文档" {
        try check(try Data(contentsOf: file).isEmpty && mediaViews.first?.kind == "file", "empty regular file")
      } else {
        try check(try FileManager.default.contentsOfDirectory(atPath: file.path).isEmpty, "empty folder")
      }
      let changed = session.document
      try check(try newAttachmentPath(filename, session: session) != "attachments/" + filename, "reserve original")
      session.undo.undo()
      try check(session.document == initial && selection() == caret
        && !FileManager.default.fileExists(atPath: file.path), "single undo restores caret and file state")
      session.undo.redo()
      try check(session.document == changed && FileManager.default.fileExists(atPath: file.path), "single redo")
      session.undo.undo()
    }
    let draft = try Session.untitled()
    defer { draft.removeUntitledBackingStore() }
    sessions.append(draft)
    activeIndex = 1
    render()
    let insertion = EditorSelection(path: [0], range: .init(location: 0, length: 0))
    restoreSelection(insertion)
    try insertNewAttachment(.folder, name: "资料", session: draft, position: 1, caret: insertion)
    try check(draft.document.children.first?["attrs"]["label"].string == "资料"
      && mediaViews.first?.kind == "folder" && focused?.nodePath == [1], "empty draft insertion")
    draft.undo.undo()
    try check(draft.document == .emptyDocument && selection() == insertion, "empty draft undo")
    activeIndex = 0
    render()
    restoreSelection(caret)
    let original = session.store.url.appendingPathComponent("attachments/项目.txt")
    let bytes = Data("保留原文件".utf8)
    try bytes.write(to: original)
    try perform("新建文档", name: "项目.txt")
    try writeNoteInPlace(session)
    try check(try Data(contentsOf: original) == bytes && mediaViews.first?.url?.lastPathComponent == "项目-01.txt",
      "do not overwrite existing files")
    try check(try BundleStore(url: session.store.url).originalDocument == session.document, "saved attachment reference")
    print("PASS native blank menus, naming, cancel, caret insertion, text file and folder, undo and redo")
  }
}
