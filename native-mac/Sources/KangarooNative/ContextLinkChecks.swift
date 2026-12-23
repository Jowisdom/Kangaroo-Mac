import AppKit
import KangarooCore

extension NativeApp {
  func contextLinkChecks() throws {
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent("kangaroo-link-dialog-" + UUID().uuidString)
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let savedSessions = sessions, savedIndex = activeIndex, savedSelection = selection()
    let previousAuto = automaticSavingEnabled, previousHandler = attachmentRenameErrorHandler
    automaticSavingEnabled = false
    defer {
      formatPopover?.close()
      sessions = savedSessions
      activeIndex = savedIndex
      attachmentRenameErrorHandler = previousHandler
      automaticSavingEnabled = previousAuto
      render()
      restoreSelection(savedSelection)
      try? fm.removeItem(at: directory)
    }
    let store = try BundleStore.create(at: directory.appendingPathComponent("测试.kangaroo"))
    let session = Session(store)
    sessions = [session]
    activeIndex = 0
    func check(_ condition: Bool, _ detail: String) throws {
      guard condition else { throw BundleFailure("Context link: " + detail) }
    }
    func linked(_ name: String, _ href: String) -> JSONValue {
      let text = JSONValue.text(EditableLinks.compose(label: name, href: href, title: "原题"))
      return DocumentModel.settingMark(text, name: "link", attributes: .object([
        "href": .string(href), "title": .string("原题"), "target": .string("_blank"),
        "rel": .string("noopener noreferrer nofollow"), "class": .null]))
    }
    func load(_ href: String, other: String? = nil) {
      var content = [linked("原名", href)]
      if let other { content += [.text(" "), linked("另一个引用", other)] }
      session.document = .object(["type": .string("doc"), "content": .array([
        .object(["type": .string("paragraph"), "content": .array(content)])])])
      session.undo.removeAllActions()
      render()
    }
    func context() throws -> LinkActionContext {
      guard let text = textViews.first, let context = linkActionContext(text, offset: 2) else {
        throw BundleFailure("Cannot select the existing link")
      }
      return context
    }
    func target(_ i: Int = 0) -> String {
      session.document.node(at: [0, i])["marks"].array.first { $0.type == "link" }?["attrs"]["href"].string ?? ""
    }
    load("https://old.test")
    var origin = try context()
    let edit = linkMenu(origin).items.first { $0.title == "编辑链接" } as? LinkMenuItem
    edit?.invokeAction()
    guard let dialog = formatPopover as? ContextLinkDialog, dialog.isShown else { throw BundleFailure("No edit link dialog") }
    try check(dialog.name.stringValue == "原名" && dialog.destination.stringValue == "https://old.test"
      && dialog.name.currentEditor()?.selectedRange == NSRange(location: 0, length: 2), "link-menu fields and selected name")
    dialog.destination.stringValue = "  "
    dialog.save()
    try check(dialog.isShown && dialog.destination.currentEditor() != nil, "invalid target keeps the dialog open")
    dialog.destination.stringValue = "https://new.test/q"
    dialog.save()
    try check(!dialog.isShown && target() == "https://new.test/q" &&
      session.document.node(at: [0, 0])["text"].string == "[原名](https://new.test/q \"原题\")", "retarget with title")
    session.undo.undo()
    try check(session.document == origin.document, "web target undo")
    origin = try context()
    do {
      try editContextLink(origin, name: "新名", destination: "https://new.test")
      throw BundleFailure("Renamed a web target")
    } catch let error as BundleFailure where error.message.contains("找不到") {}
    try check(session.document == origin.document, "failure preserves document")

    for inside in [false, true] {
      let parent = inside ? store.url.appendingPathComponent("attachments") : directory
      try fm.createDirectory(at: parent, withIntermediateDirectories: true)
      let source = parent.appendingPathComponent("old.txt"), targetURL = parent.appendingPathComponent("改名.txt")
      let oldHref = inside ? "attachments/old.txt" : "../old.txt"
      try Data("one".utf8).write(to: source)
      load(oldHref, other: oldHref)
      origin = try context()
      try editContextLink(origin, name: "改名.txt", destination: oldHref)
      let after = session.document
      try check(session.undo.undoActionName == "编辑链接", "rename shares the context editor history label")
      try check(fm.fileExists(atPath: targetURL.path) && !fm.fileExists(atPath: source.path), "rename real target")
      for index in [0, 2] {
        let run = session.document.node(at: [0, index])
        try check(editableFileURL(target(index), root: store.url)?.path == targetURL.path
          && MarkdownLinkSource(run["text"].string)?.href == target(index), "the edited reference resolves to the actual filename")
      }
      try check(session.document.node(at: [0, 2])["marks"].array.first?["attrs"]["title"].string
        .contains("[kangaroo-attachment-id=") == true, "sibling reference received file identity")
      session.undo.undo()
      try check(session.document == origin.document && fm.fileExists(atPath: source.path), "compound undo")
      session.undo.redo()
      try check(session.document == after && fm.fileExists(atPath: targetURL.path), "compound redo")
      var failure = false
      attachmentRenameErrorHandler = { _ in failure = true }
      try Data("external occupant".utf8).write(to: source)
      session.undo.undo()
      try check(failure && session.document == after && fm.fileExists(atPath: targetURL.path)
        && (try Data(contentsOf: source)) == Data("external occupant".utf8), "conflicting undo is retryable")
      try fm.removeItem(at: source)
      session.undo.undo()
      try check(session.document == origin.document && fm.fileExists(atPath: source.path), "undo after resolving conflict")
    }
    let escapedName = "文件 #?%20.txt"
    let old = store.url.appendingPathComponent("attachments/a#b.txt")
    try Data("special".utf8).write(to: old)
    load("attachments/a%23b.txt")
    try editContextLink(context(), name: escapedName, destination: "attachments/a%23b.txt")
    let specialFile = old.deletingLastPathComponent().appendingPathComponent(escapedName)
    try check(try resolvedLink(context())?.url.path == specialFile.path && fm.fileExists(atPath: specialFile.path),
      "reserved and literal percent characters remain openable")
    let reopened = try BundleStore(url: session.store.url)
    try check(reopened.originalDocument == session.document, "same special filename after reopening")
    let remoteFile = directory.appendingPathComponent("old.txt")
    let card = JSONValue.object(["type": .string("kangarooAttachment"), "attrs": .object([
      "id": .string("stable"), "href": .string("attachments/a%23b.txt"), "label": .string("资料"),
      "identity": .string("old"), "unknown": .string("retained")])])
    session.document = .object(["type": .string("doc"), "content": .array([card, .paragraph()])])
    render()
    guard let view = mediaViews.first else { throw BundleFailure("Missing card view") }
    view.onEditAttachmentLink?()
    guard let cardDialog = formatPopover as? ContextLinkDialog, cardDialog.isShown else { throw BundleFailure("Missing attachment link dialog") }
    cardDialog.destination.stringValue = remoteFile.path
    cardDialog.save()
    let attrs = session.document.node(at: [0])["attrs"]
    try check(attrs["href"].string == remoteFile.absoluteString && attrs["identity"] == .null
      && attrs["unknown"].string == "retained" && selectedMediaPath == [0]
      && mediaViews.first?.url?.path == remoteFile.path, "card retargets to an external file without changing its identity fields")
    session.undo.undo()
    try check(session.document.node(at: [0]) == card, "card retarget undo")
    print("PASS native context link editor: actual context menu, selected name, validation, retained title, sibling links, file renames, conflicting Undo and Redo.")
  }
}
