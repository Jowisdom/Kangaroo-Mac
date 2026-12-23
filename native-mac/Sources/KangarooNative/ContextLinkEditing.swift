import AppKit
import KangarooCore

extension NativeApp {
  func editableFileURL(_ reference: String, root: URL) -> URL? {
    if let path = try? DocumentAssets.relativePath(reference) { return try? BundleStore.safeURL(path, in: root) }
    return AttachmentReferences.fileURL(reference, root: root)
  }

  func linkedMediaURL(_ reference: String, session: Session) throws -> URL {
    if let cached = session.remotePreviews[reference] { return cached }
    if (try? DocumentAssets.relativePath(reference)) != nil { return try assetURL(reference, session: session) }
    guard let url = editableFileURL(reference, root: session.store.resourceRoot) else { throw BundleFailure("附件不是本地文件。") }
    return url
  }

  func attachmentLinkContext(at path: [Int], session: Session) throws -> LinkActionContext {
    let node = session.document.node(at: path)
    guard current === session, MediaEditing.types.contains(node.type),
      let range = mediaRange(path) else { throw BundleFailure("附件位置已改变，请重新选择。") }
    let href = node["attrs"][node.type == "image" ? "src" : "href"].string
    let label = node["attrs"][node.type == "image" ? "alt" : "label"].string
    let context = NativeLinkContext(range: range, label: label.isEmpty ? (href as NSString).lastPathComponent : label,
      href: href, source: nil)
    return LinkActionContext(session: session, document: session.document, bundle: session.store.url, link: context, nodePath: path)
  }

  func editContextLink(_ context: LinkActionContext, name input: String, destination: String) throws {
    try validateLinkMutation(context)
    let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let value = destination.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !value.isEmpty else { throw BundleFailure("请填写显示名称和目标路径。") }
    let session = context.session, root = context.bundle.standardizedFileURL
    var href = value.hasPrefix("/") ? URL(fileURLWithPath: value).absoluteString : value
    var move: (source: URL, target: URL, relative: String?, directory: Bool)?
    let image = context.nodePath.map { context.document.node(at: $0).type == "image" } ?? false
    // Image alt text describes the image. Editing it must not rename the file.
    if name != context.link.label && !image {
      guard name != ".", name != "..", !name.contains("/"), !name.contains("\\"), !name.utf8.contains(0)
      else { throw BundleFailure("名称必须是文件或文件夹名称，不能包含斜杠。") }
      guard let source = editableFileURL(href, root: root) else {
        throw BundleFailure("找不到目标文件或文件夹，无法重命名。")
      }
      let relative = WorkspaceFiles.relative(source, to: root)
      var directory: ObjCBool = false
      let exists = FileManager.default.fileExists(atPath: source.path, isDirectory: &directory)
      let stagedDirectory = relative.map { session.stagedDirectories.contains($0) } ?? false
      guard exists || stagedDirectory || relative.flatMap({ session.stagedAssets[$0] }) != nil else {
        throw BundleFailure("找不到目标文件或文件夹，无法重命名。")
      }
      let target = source.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
      if target.path != source.path {
        guard !sessions.contains(where: { WorkspaceFiles.contains($0.store.url, in: source) }) else {
          throw BundleFailure("无法在编辑链接时重命名已打开的文档或其上级目录。")
        }
        if let relative, !relative.hasPrefix("attachments/") {
          // Bundle control files belong to the store's own atomic save transaction.
          let reserved = ["manifest.json", session.store.manifest["document"]["file"].string,
            session.store.manifest["markdown"]["file"].string, "document.json", "text.md"]
          if reserved.contains(relative) || relative == "attachments" { throw BundleFailure("此路径用于存储文档。") }
        }
        move = (source, target, relative, directory.boolValue || stagedDirectory)
        href = value.hasPrefix("/") || value.lowercased().hasPrefix("file:")
          ? target.absoluteString : AttachmentReferences.encodedRelativePath(target, from: root)
      }
    }

    let edited: JSONValue
    var caret: EditorSelection
    if let path = context.nodePath {
      var node = context.document.node(at: path)
      if name != context.link.label { node["attrs"][image ? "alt" : "label"] = .string(name) }
      if href != context.link.href { node["attrs"]["identity"] = .null }
      if let move, let id = attachmentIdentity(at: move.source)?.0 { node["attrs"]["identity"] = .string(id) }
      node["attrs"][image ? "src" : "href"] = .string(href)
      var document = context.document
      document.replace(at: path, with: node)
      edited = document
      caret = EditorSelection(path: path, range: .init(location: 0, length: 0), mediaPath: path)
    } else {
      let link = context.link
      let title = link.source.flatMap(MarkdownLinkSource.init)?.title ?? ""
      // A file href in the document is already escaped. Encode raw path segments once,
      // including a literal percent sign, so the edited link opens the renamed file.
      if move == nil, value != context.link.href, !value.hasPrefix("/"),
        editableFileURL(value, root: root) != nil, !value.lowercased().hasPrefix("file:") {
        href = value.components(separatedBy: "/").map { DocumentAssets.encodedPath($0.removingPercentEncoding ?? $0) }
          .joined(separator: "/")
      }
      let source = EditableLinks.compose(label: name, href: href, title: title, encodedHref: true)
      let slice = try DocumentModel.slice(context.document, from: link.range.from, to: link.range.to)
      var text = slice.content.first(where: { $0.type == "text" }) ?? .text("")
      text["text"] = .string(source)
      text = DocumentModel.settingMark(text, name: "link", attributes: nil)
      text = DocumentModel.settingMark(text, name: "link", attributes: .object([
        "href": .string(href), "class": .null, "target": .string("_blank"),
        "rel": .string("noopener noreferrer nofollow"), "title": title.isEmpty ? .null : .string(title)]))
      let edit = try DocumentModel.replaceFitted(context.document, from: link.range.from, to: link.range.to,
        with: DocumentSlice(content: [text]))
      edited = edit.document
      caret = EditorSelection(path: [], range: .init(location: 0, length: 0),
        documentRange: DocumentSelection(anchor: edit.caret, head: edit.caret))
    }
    guard let move else {
      change(edited, session: session, rerender: true, afterSelection: caret)
      restoreSelection(caret)
      return
    }
    let updated = try AttachmentReferences.rename(edited, root: root, from: move.source, to: move.target, directory: move.directory,
      identity: attachmentIdentity(at: move.source)?.0)
    // Updating earlier references can change both the block start and the label's offset.
    if let position = caret.documentRange?.head,
      let block = DocumentModel.textBlocks(in: edited).first(where: { $0.start <= position && position <= $0.start + $0.length }) {
      let old = EditableLinks.markedMatches(in: block.node.children)
      let new = EditableLinks.markedMatches(in: updated.node(at: block.path).children)
      if let index = old.firstIndex(where: { NSMaxRange($0.range) == position - block.start }), new.indices.contains(index) {
        caret = EditorSelection(path: block.path, range: .init(location: NSMaxRange(new[index].range), length: 0))
      }
    }
    if let path = move.relative, path.hasPrefix("attachments/") {
      try renameAttachment(path, to: name, session: session, restoring: updated, caret: caret, actionName: "编辑链接")
    } else {
      guard let identity = attachmentIdentity(at: move.source)?.0 else { throw BundleFailure("无法读取目标文件标识。") }
      try moveLinkedFile(move.source, to: move.target, identity: identity,
        session: session, document: updated, caret: caret)
    }
  }

  private func moveLinkedFile(_ source: URL, to target: URL, identity: String,
    session: Session, document: JSONValue, caret: EditorSelection?) throws {
    guard current === session, session.store.warning == nil else { throw BundleFailure("文档已切换或已设为只读。") }
    try requireAutomaticSaveFinished(session)
    guard attachmentIdentity(at: source)?.0 == identity else { throw BundleFailure("目标文件已被替换。") }
    let before = session.document, beforeCaret = selection()
    try WorkspaceFiles.moveExclusive(source, to: target)
    let undo = session.undo
    undo.disableUndoRegistration()
    change(document, session: session, rerender: true, afterSelection: caret)
    undo.enableUndoRegistration()
    let group = undo.groupingLevel == 0
    if group { undo.beginUndoGrouping() }
    undo.registerUndo(withTarget: self) { owner in
      owner.undoLinkedFileMove(target, to: source, identity: identity, session: session, document: before, caret: beforeCaret)
    }
    undo.setActionName("编辑链接")
    if group { undo.endUndoGrouping() }
  }

  private func undoLinkedFileMove(_ source: URL, to target: URL, identity: String,
    session: Session, document: JSONValue, caret: EditorSelection?) {
    do {
      try moveLinkedFile(source, to: target, identity: identity, session: session, document: document, caret: caret)
    } catch {
      session.undo.retainFailedAction(name: "编辑链接") { [weak self] in
        self?.undoLinkedFileMove(source, to: target, identity: identity, session: session, document: document, caret: caret)
      }
      if let handler = attachmentRenameErrorHandler { handler(error) }
      else { DispatchQueue.main.async { [weak self] in self?.show(error) } }
    }
  }
}
