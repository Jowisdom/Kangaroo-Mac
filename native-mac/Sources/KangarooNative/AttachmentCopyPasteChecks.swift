import AppKit
import KangarooCore

extension NativeApp {
  private func attachmentMenuChecks(in directory: URL) throws {
    let board = NSPasteboard.editorClipboard
    board.clearContents()
    defer { board.clearContents() }
    let store = try BundleStore.create(at: directory.appendingPathComponent("Menus.kangaroo"))
    let file = "attachments/报表 #1.txt"
    let bytes = Data("local".utf8)
    let node = JSONValue.object(["type": .string("kangarooAttachment"), "attrs": .object([
      "id": .string("first"), "href": .string(DocumentAssets.encodedPath(file)), "label": .string("报表 #1.txt")])])
    try store.save(.object(["type": .string("doc"), "content": .array([node, .paragraph("尾段")])]), assets: [file: bytes])
    let session = Session(try BundleStore(url: store.url))
    sessions = [session]
    activeIndex = 0
    render()
    let initial = session.document
    func check(_ ok: Bool, _ message: String) throws {
      guard ok else { throw BundleFailure("Attachment context menu: " + message) }
    }
    guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
      eventNumber: 1, clickCount: 1, pressure: 1) else { throw BundleFailure("Missing right click") }
    func menu() throws -> NSMenu {
      guard let card = mediaViews.first(where: { $0.path == [0] }), let menu = card.menu(for: event)
      else { throw BundleFailure("Missing attachment card") }
      menu.update()
      return menu
    }
    func perform(_ title: String) throws {
      let items = try menu()
      guard let item = items.item(withTitle: title), item.isEnabled else { throw BundleFailure("Disabled " + title) }
      items.performActionForItem(at: items.index(of: item))
    }
    let empty = try menu()
    try check(empty.items.filter { !$0.isSeparatorItem }.map(\.title) ==
      ["预览", "打开", "在访达中显示", "剪切", "复制", "粘贴", "粘贴为副本", "重命名", "从正文移除"]
      && empty.items.allSatisfy { $0.submenu == nil }, "flat grouped actions")
    try check(empty.item(withTitle: "粘贴")?.isEnabled == false && empty.item(withTitle: "粘贴为副本")?.isEnabled == false,
      "empty clipboard")
    try perform("复制")
    let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    try check(urls?.first?.path == store.url.appendingPathComponent(file).path &&
      board.string(forType: .string) == "报表 #1.txt" && canPasteAttachmentCopy(), "Finder, filename and local slice")
    try perform("粘贴")
    try check(session.document.children.count == 3 && session.document.children[0] == node
      && session.document.children[1]["attrs"]["href"] == node["attrs"]["href"]
      && session.document.children[1]["attrs"]["id"] != node["attrs"]["id"] && session.stagedAssets.isEmpty,
      "paste after original reuses the file")
    session.undo.undo()
    try check(session.document == initial, "undo ordinary paste")
    try perform("粘贴为副本")
    let copied = session.document.children[1]
    guard let path = try DocumentAssets.relativePath(copied["attrs"]["href"].string) else {
      throw BundleFailure("Missing independent copy")
    }
    try check(session.document.children.first == node && path != file, "copy leaves original intact")
    try check(try Data(contentsOf: store.url.appendingPathComponent(path)) == bytes, "independent bytes")
    session.undo.undo()
    session.undo.undo()
    try check(session.document == initial && !FileManager.default.fileExists(atPath: store.url.appendingPathComponent(path).path),
      "undo independent paste")
    board.clearContents()
    board.setString("新段落", forType: .string)
    try check(try menu().item(withTitle: "粘贴为副本")?.isEnabled == false, "plain text")
    try perform("粘贴")
    try check(session.document.children.first == node && session.document.children[1].children.first?["text"].string == "新段落"
      && session.document.children.last == initial.children.last, "text below card")
    session.undo.undo()
    board.clearContents()
    let external = directory.appendingPathComponent("外部文件.txt")
    try bytes.write(to: external)
    board.writeObjects([external as NSURL])
    try check(!canPasteAttachmentCopy(), "Finder file")
    try perform("粘贴")
    try check(session.document.children.first == node && session.document.children[1].type == node.type &&
      session.document.children[1]["attrs"]["href"] != node["attrs"]["href"], "Finder import below card")
    session.undo.undo()
    try perform("剪切")
    try check(!canPasteAttachmentCopy() && session.document.children.first != node
      && FileManager.default.fileExists(atPath: store.url.appendingPathComponent(file).path), "cut keeps file")
    session.undo.undo()
    try perform("从正文移除")
    try check(AttachmentSidebarContents(session).unreferenced.contains { $0.path == file }, "remove leaves unused file")
    session.undo.undo()
    restoreSelection(EditorSelection(path: [1], range: NSRange(location: 0, length: 0)))
    let textMenu = focused?.menu(for: event)
    if let textMenu { installPasteItems(in: textMenu) }
    textMenu?.update()
    try check(textMenu?.item(withTitle: "粘贴") != nil && textMenu?.items.filter { $0.title == "粘贴为副本" }.count == 1, "text paste commands")
    let target = Session(try BundleStore.create(at: directory.appendingPathComponent("Foreign.kangaroo")))
    try perform("复制")
    sessions.append(target)
    activeIndex = 1
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    try check(!canPasteAttachmentCopy() && pasteDocument() && target.stagedAssets[file] == bytes,
      "cross-document clipboard imports one independent file")
    print("PASS native card and text menus, empty, text, Finder, paste after card, independent copy, undo, cut and remove.")
  }

  func attachmentCopyPasteChecks() throws {
    let oldSessions = sessions, oldIndex = activeIndex
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let board = NSPasteboard.withUniqueName()
    defer {
      board.releaseGlobally()
      sessions = oldSessions
      activeIndex = oldIndex
      render()
      try? FileManager.default.removeItem(at: directory)
    }
    func check(_ success: Bool, _ label: String) throws {
      if !success { throw BundleFailure("粘贴附件副本测试失败：" + label) }
    }
    try attachmentMenuChecks(in: directory)
    try editorAttachmentCreationChecks(in: directory)
    let source = Session(try BundleStore.create(at: directory.appendingPathComponent("Source.kangaroo")))
    let target = Session(try BundleStore.create(at: directory.appendingPathComponent("Target.kangaroo")))
    let folder = "attachments/资料", item = "attachments/资料/file.txt", image = "attachments/images/pic.png"
    let original = AssetTree(files: [item: Data([1]), image: Data([0x42])], directories: [folder, folder + "/empty"])
    try original.write(into: source.store.url)
    func attachment(_ type: String, _ path: String) -> JSONValue {
      .object(["type": .string(type), "attrs": .object([
        type == "image" ? "src" : "href": .string(DocumentAssets.encodedPath(path)),
        "label": .string("展示名称"), "title": .string("附件标题"), "id": .string(UUID().uuidString)])])
    }
    var refs = [attachment("kangarooAttachment", folder), attachment("kangarooAttachment", item),
      attachment("kangarooAttachment", item), attachment("image", image)]
    refs[2]["attrs"]["title"] = .string("最后一个标题")
    source.document = .object(["type": .string("doc"), "content": .array(refs + [.paragraph("末行")])])
    sessions = [source, target]
    activeIndex = 0
    render()
    selectEntireDocument()
    try check(copyDocumentSelection(to: board), "复制原文")
    let document = source.document
    restoreSelection(EditorSelection(path: [4], range: NSRange(location: 2, length: 0)))
    try Data([2, 3]).write(to: source.store.url.appendingPathComponent(item))
    try pasteAttachmentCopy(from: board, session: source)
    let copied = source.document
    let paths = try DocumentAssets.references(in: copied.children)
    try check(paths.isSuperset(of: ["attachments/资料-01", "attachments/file.txt", "attachments/images/pic-01.png"]),
      "目录、目录内部单独引用及图片位置")
    let files = copied.children.filter { $0["attrs"]["href"].string == "attachments/file.txt" }
    try check(files.count == 2 && files[0]["attrs"]["identity"].string != ""
      && files[0]["attrs"]["identity"] == files[1]["attrs"]["identity"]
      && files[0]["attrs"]["label"].string == "file.txt", "重复引用、独立文件身份与标签")
    try check(mediaViews.contains { $0.titleLabel.stringValue == "资料-01" }
      && mediaViews.contains { $0.titleLabel.stringValue == "file.txt" }, "卡片显示实际副本名称")
    try check(files.allSatisfy { $0["attrs"]["id"].string.hasPrefix("att-")
      && $0["attrs"]["title"].string == "最后一个标题 [kangaroo-attachment-id=" + $0["attrs"]["identity"].string + "]" },
      "重复媒体更新节点 ID 并共用目标文件的标题与身份信息")
    let published = source.store.url.appendingPathComponent("attachments/file.txt")
    try check(try Data(contentsOf: published) == Data([2,3])
      && FileManager.default.fileExists(atPath: source.store.url.appendingPathComponent("attachments/资料-01/empty").path),
      "粘贴时原件内容、空目录以及保存前发布")
    source.undo.undo()
    try check(source.document == document && FileManager.default.fileExists(atPath: published.path)
      && AttachmentSidebarContents(source).unreferenced.contains { $0.path == "attachments/file.txt" },
      "第一次撤销正文，副本进入未引用区")
    source.undo.undo()
    try check(source.document == document && !FileManager.default.fileExists(atPath: published.path)
      && FileManager.default.fileExists(atPath: source.store.url.appendingPathComponent(item).path), "整组撤销")
    source.undo.redo()
    try check(source.document == document && FileManager.default.fileExists(atPath: published.path),
      "第一次重做只恢复文件")
    source.undo.redo()
    try check(source.document == copied && FileManager.default.fileExists(atPath: published.path), "第二次重做恢复正文")
    activeIndex = 1
    render()
    let payload: JSONValue = .object(["operation": .string("copy"), "bundlePath": .string(source.store.url.path),
      "slice": .object(["content": .array([refs[1]])]),
      "attachments": .object([refs[1]["attrs"]["href"].string: .object(["absolutePath": .string(source.store.url.appendingPathComponent(item).path)])])])
    board.clearContents()
    board.setData(try payload.encoded(), forType: Self.v3SliceType)
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    try check(attachmentCopyContextMenu().items.map(\.title) == ["粘贴", "粘贴为副本"] && !canPasteAttachmentCopy(from: board), "原版剪贴板打开正文右键菜单")
    try pasteAttachmentCopy(from: board, session: target)
    try check(try Data(contentsOf: target.store.url.appendingPathComponent("attachments/file.txt")) == Data([2,3]), "原版片段跨文档")
    try check(target.document.children.contains { $0["attrs"]["id"] == refs[1]["attrs"]["id"] },
      "目标文档未占用时保留原节点 ID")
    let menu = NSApp.mainMenu?.item(withTitle: "编辑")?.submenu?.item(withTitle: "粘贴为副本")
    try check(menu?.keyEquivalent == "v" && menu?.keyEquivalentModifierMask == [.command,.shift], "编辑菜单快捷键")
    var bad = payload
    for test in ["cut", "missing", "plain"] {
      board.clearContents()
      switch test {
      case "cut": bad["operation"] = .string("cut")
      case "missing":
        bad = payload
        bad["slice"]["content"] = .array([refs[1], attachment("kangarooAttachment","attachments/missing-file")])
      default: break
      }
      if test != "plain" { board.setData(try bad.encoded(), forType: Self.v3SliceType) }
      else { board.setString("正文", forType: .string) }
      let before = target.document
      var rejected = false
      do { try pasteAttachmentCopy(from: board, session: target) } catch { rejected = true }
      try check(rejected && target.document == before && !FileManager.default.fileExists(
        atPath: target.store.url.appendingPathComponent("attachments/file-01.txt").path), test)
    }
    let table = try TableClipboard.fromTSV("A\tB\tC\nD\tE\tF")
    let gridDocument: JSONValue = .object(["type": .string("doc"), "content": .array([table])])
    target.document = gridDocument
    target.undo.removeAllActions()
    render()
    let cells = TableCellSelection(path: [0], rows: 0...1, columns: 0...1)
    restoreSelection(EditorSelection(path: [0], range: .init(location: 0, length: 0), tableCells: cells))
    board.clearContents()
    board.setData(try payload.encoded(), forType: Self.v3SliceType)
    try pasteAttachmentCopy(from: board, session: target)
    try check(target.document.node(at: [0,1,1,0]).type == "kangarooAttachment"
      && target.document.node(at: [0,0,0]).children == [.paragraph()]
      && target.document.node(at: [0,0,2]) == table.node(at: [0,2]),
      "矩形选区只向活动单元格插入，保留选区外单元格")
    target.undo.undo()
    try check(target.document == gridDocument && selectedTableCells?.rows == 0...1, "撤销恢复表格内容与选区")
    print("PASS native paste as attachment copy: menu, clipboard, duplicate references, images, folders, current bytes, undo and redo.")
  }
}
