import AppKit
import KangarooCore

/// A copy is published by an exclusive rename. The inverse keeps its inode and
/// contents in a hidden same-volume location until the redo action is discarded.
private final class PublishedAttachments {
  var root: URL
  let transfers: [AttachmentRename]

  init(root: URL, transfers: [AttachmentRename]) { self.root = root; self.transfers = transfers }
  deinit {
    for transfer in transfers where (try? transfer.state(in: root)) == false {
      if let source = try? BundleStore.safeURL(transfer.source, in: root) {
        try? FileManager.default.removeItem(at: source)
      }
    }
  }
  func apply(in destination: URL, reverse: Bool) throws {
    // Check the group before touching any file, including both sides of each rename.
    for transfer in transfers where try transfer.state(in: destination) != reverse {
      throw BundleFailure("附件状态已改变，无法撤销或重做。")
    }
    root = destination
    var applied: [AttachmentRename] = []
    do {
      for transfer in transfers {
        try transfer.apply(in: root, reverse: reverse)
        applied.append(transfer)
      }
    } catch {
      for transfer in applied.reversed() { try transfer.apply(in: root, reverse: !reverse) }
      throw error
    }
  }
}

private struct AttachmentPublicationEdit {
  let before: JSONValue
  let after: JSONValue
  let beforeCaret: EditorSelection?
  let afterCaret: EditorSelection?
}

extension NativeApp {
  func copyAttachmentFile(_ entry: AttachmentSidebarEntry, session: Session,
    pasteboard: NSPasteboard = .editorClipboard, cacheDirectory: URL? = nil) throws {
    _ = try existingAttachment(entry.path, session: session)
    let node: JSONValue
    if let path = entry.nodePath {
      node = session.document.node(at: path)
      let key = node.type == "image" ? "src" : "href"
      guard MediaEditing.types.contains(node.type),
        try DocumentAssets.relativePath(node["attrs"][key].string) == entry.path
      else { throw BundleFailure("原附件位置已变更，请重新选择附件。") }
    } else {
      let asset = ImportedAsset(name: (entry.path as NSString).lastPathComponent, path: entry.path,
        directory: entry.directory, image: !entry.directory && AttachmentNames.isImageFilename(entry.path))
      node = try importedNode(asset, assets: session.stagedTree, session: session)
    }
    try writeDocumentSlice(DocumentSlice(content: [node]), session: session, to: pasteboard,
      cacheDirectory: cacheDirectory)
  }

  func removeAttachmentReference(at path: [Int]) {
    guard let session = current, session.store.warning == nil,
      let range = mediaRange(path) else { return }
    focused?.unmarkText()
    do {
      let result = try DocumentModel.replaceFitted(session.document, from: range.from, to: range.to,
        with: DocumentSlice(content: []))
      change(result.document, session: session, rerender: true, afterPosition: range.from)
    } catch { show(error) }
  }

  func requestAttachmentDuplicate(_ path: String, session: Session, nodePath: [Int]? = nil) {
    guard current === session, session.store.warning == nil else { return }
    let root = session.store.url
    let expected = nodePath.map { session.document.node(at: $0) }
    let source: URL
    do { source = try existingAttachment(path, session: session) }
    catch { show(error); return }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let snapshot = Result { try AssetTree.read(source, as: path) }
      DispatchQueue.main.async {
        guard let self, self.current === session, session.store.url == root else { return }
        self.performAfterAutomaticSaves {
          guard self.current === session, session.store.url == root, session.store.warning == nil else { return }
          do {
            try self.duplicateAttachment(path, session: session, nodePath: nodePath, expected: expected,
              snapshot: snapshot.get())
          } catch { self.show(error) }
        }
      }
    }
  }

  func duplicateAttachment(_ path: String, session: Session, nodePath: [Int]? = nil,
    expected: JSONValue? = nil, snapshot: AssetTree? = nil) throws {
    guard current === session, session.store.warning == nil else { return }
    try requireAutomaticSaveFinished(session)
    let staged = session.stagedTree
    let name = (path as NSString).lastPathComponent
    let target = try DocumentAssets.uniquePath(filename: name, root: session.store.url,
      staged: staged.files, directories: staged.directories)
    let tree = try snapshot?.remapped(from: path, to: target)
      ?? AssetTree.read(existingAttachment(path, session: session), as: target)
    let edit: FittedDocumentEdit?
    if let nodePath {
      var node = session.document.node(at: nodePath)
      guard expected.map({ $0 == node }) ?? true, let range = mediaRange(nodePath) else {
        throw BundleFailure("原附件位置已变更，请重新选择附件。")
      }
      let isImage = node.type == "image"
      guard ["image", "kangarooAttachment", "kangarooPdf", "kangarooVideo"].contains(node.type) else {
        throw BundleFailure("当前位置不是附件。")
      }
      node["attrs"][isImage ? "src" : "href"] = .string(DocumentAssets.encodedPath(target))
      node["attrs"][isImage ? "alt" : "label"] = .string((target as NSString).lastPathComponent)
      node["attrs"]["identity"] = .null
      node["attrs"]["id"] = .string(node.type + "-" + UUID().uuidString.lowercased())
      edit = try DocumentModel.replaceFitted(session.document, from: range.to, to: range.to,
        with: DocumentSlice(content: [node]))
    } else { edit = nil }
    let before = session.document
    let beforeCaret = selection()
    guard let publication = try publishAttachmentFiles([target], tree: tree, session: session) else { return }
    var historyEdit: AttachmentPublicationEdit?
    if let edit {
      // A same-volume publication preserves this identity through history.
      var document = edit.document
      if let copied = copiedAttachmentPath(in: document, href: DocumentAssets.encodedPath(target)),
        let metadata = try? FileManager.default.attributesOfItem(atPath: session.store.url.appendingPathComponent(target).path),
        let device = metadata[.systemNumber], let inode = metadata[.systemFileNumber] {
        var node = document.node(at: copied)
        node["attrs"]["identity"] = .string("\(device):\(inode)")
        document.replace(at: copied, with: node)
      }
      applyAttachmentDocument(document, caret: nil, session: session)
      restoreSelection(point(for: edit.caret))
      historyEdit = AttachmentPublicationEdit(before: before, after: document,
        beforeCaret: beforeCaret, afterCaret: selection())
    } else {
      rebuildAttachmentSidebar()
    }
    registerAttachmentPublication(publication, session: session, reverse: true, action: "创建附件副本", edit: historyEdit)
  }

  private func copiedAttachmentPath(in document: JSONValue, href: String, path: [Int] = []) -> [Int]? {
    if [document["attrs"]["href"].string, document["attrs"]["src"].string].contains(href) { return path }
    for (index, child) in document.children.enumerated() {
      if let found = copiedAttachmentPath(in: child, href: href, path: path + [index]) { return found }
    }
    return nil
  }

  func insertNewAttachment(_ kind: EditorAttachmentKind, name: String, session: Session,
    position: Int, caret: EditorSelection?) throws {
    guard session === current, session.store.warning == nil, !session.store.isMarkdownFile else { return }
    try requireAutomaticSaveFinished(session)
    var filename = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if kind == .file, !filename.isEmpty, (filename as NSString).pathExtension.isEmpty {
      filename += ".txt"
    }
    let path = try newAttachmentPath(filename, session: session)
    let tree = kind == .file ? AssetTree(files: [path: Data()]) : AssetTree(directories: [path])
    let item = ImportedAsset(name: (path as NSString).lastPathComponent, path: path, directory: kind == .folder)
    let node = try importedNode(item, assets: tree, session: session)
    let before = session.document
    let edit = try DocumentModel.replaceFitted(before, from: before == .emptyDocument ? 0 : position,
      to: before == .emptyDocument ? DocumentModel.contentSize(before) : position,
      with: DocumentSlice(content: [node, .paragraph()]))
    // Publish only after the insertion has been validated. A single undo
    // restores both the filesystem and the text, including the original caret.
    guard let publication = try publishAttachmentFiles([path], tree: tree, session: session) else { return }
    applyAttachmentDocument(edit.document, caret: nil, position: edit.caret, session: session)
    let history = AttachmentPublicationEdit(before: before, after: session.document,
      beforeCaret: caret, afterCaret: selection())
    registerAttachmentPublication(publication, session: session, reverse: true,
      action: kind.title, edit: history)
  }

  func publishAttachmentPaste(paths: [String], tree: AssetTree, session: Session,
    edit: () throws -> (document: JSONValue, caret: Int)) throws {
    guard let publication = try publishAttachmentFiles(paths, tree: tree, session: session) else {
      throw BundleFailure("复制的内容不包含附件。")
    }
    let result: (document: JSONValue, caret: Int)
    do { result = try edit() }
    catch {
      try publication.apply(in: session.store.url, reverse: true)
      throw error
    }
    // In v3 the first Undo removes the pasted text. The copies appear under
    // unreferenced attachments until the second Undo removes the files.
    registerAttachmentPublication(publication, session: session, reverse: true,
      action: "粘贴附件副本", edit: nil)
    change(result.document, session: session, rerender: true, afterPosition: result.caret)
  }

  func publishUnreferencedAttachments(_ paths: [String], tree: AssetTree, session: Session, action: String = "导入未引用附件") throws {
    guard let publication = try publishAttachmentFiles(paths, tree: tree, session: session) else { return }
    registerAttachmentPublication(publication, session: session, reverse: true, action: action, edit: nil)
    if current === session { rebuildAttachmentSidebar() }
  }

  private func publishAttachmentFiles(_ paths: [String], tree: AssetTree, session: Session) throws -> PublishedAttachments? {
    try requireAutomaticSaveFinished(session)
    let root = session.store.url
    var transfers: [AttachmentRename] = []
    var staged: [URL] = []
    do {
      for path in Set(paths).sorted() {
        let subtree = tree.subtree(path)
        guard subtree.files[path] != nil || subtree.directories.contains(path) else { continue }
        let parent = (path as NSString).deletingLastPathComponent
        let holding = parent + "/.kangaroo-attachment-history-" + UUID().uuidString.lowercased()
        let source = try BundleStore.safeURL(holding, in: root)
        staged.append(source)
        try subtree.remapped(from: path, to: holding).write(into: root)
        transfers.append(try AttachmentRename.prepare(from: holding, to: path, in: root))
      }
      guard !transfers.isEmpty else { return nil }
      let publication = PublishedAttachments(root: root, transfers: transfers)
      try publication.apply(in: root, reverse: false)
      return publication
    } catch {
      for url in staged { try? FileManager.default.removeItem(at: url) }
      throw error
    }
  }

  private func applyAttachmentDocument(_ document: JSONValue, caret: EditorSelection?, position: Int? = nil,
    session: Session) {
    session.undo.disableUndoRegistration()
    defer { session.undo.enableUndoRegistration() }
    change(document, session: session, rerender: current === session, afterSelection: caret, afterPosition: position)
  }

  private func registerAttachmentPublication(_ publication: PublishedAttachments, session: Session, reverse: Bool,
    action: String, edit: AttachmentPublicationEdit?) {
    let group = session.undo.groupingLevel == 0
    if group { session.undo.beginUndoGrouping() }
    session.undo.registerUndo(withTarget: self) { [weak session] target in
      guard let session else { return }
      target.applyAttachmentPublication(publication, session: session, reverse: reverse, action: action, edit: edit)
    }
    session.undo.setActionName(action)
    if group { session.undo.endUndoGrouping() }
  }

  private func applyAttachmentPublication(_ publication: PublishedAttachments, session: Session, reverse: Bool,
    action: String, edit: AttachmentPublicationEdit?) {
    do {
      if reverse { session.restoreManagedImages(at: publication.transfers.map(\.destination)) }
      try publication.apply(in: session.store.url, reverse: reverse)
      if let edit {
        applyAttachmentDocument(reverse ? edit.before : edit.after,
          caret: reverse ? edit.beforeCaret : edit.afterCaret, session: session)
      } else if current === session { rebuildAttachmentSidebar() }
      registerAttachmentPublication(publication, session: session, reverse: !reverse, action: action, edit: edit)
    } catch {
      session.undo.retainFailedAction(name: action) { [weak self, weak session] in
        guard let self, let session else { return }
        self.applyAttachmentPublication(publication, session: session, reverse: reverse, action: action, edit: edit)
      }
      reportTrashError(error)
    }
  }

  @objc func cleanUnreferencedAttachments() {
    guard let session = current, session.store.warning == nil else { return }
    performAfterAutomaticSaves { [weak self] in
      guard let self, self.current === session else { return }
      do { try self.confirmAttachmentCleanup(session) { $0.runModal() == .alertSecondButtonReturn } }
      catch { self.reportTrashError(error) }
    }
  }

  func confirmAttachmentCleanup(_ session: Session, confirm: (NSAlert) -> Bool) throws {
    guard current === session, session.store.warning == nil else { return }
    try session.attachmentLocations.checkCleanup(session)
    // First save copies the private draft bundle. Capture file identities in
    // the published bundle so comparing them after confirmation stays valid.
    if session.isUntitled {
      guard try saveSession(session), current === session, !session.isUntitled else { return }
      try session.attachmentLocations.checkCleanup(session)
    }
    let root = session.store.url
    let entries = AttachmentSidebarContents(session).unreferenced
    var expected = [String: MediaFileState]()
    for entry in entries {
      if let url = try? BundleStore.safeURL(entry.path, in: root) {
        expected[entry.path] = MediaFileState(url)
      }
    }
    let paths = entries.map(\.path).filter { expected[$0] != nil }
    guard !paths.isEmpty, confirm(RecycleBinAction.cleanup(paths.count).alert()),
      current === session, session.store.url == root else { return }
    try trashUnreferencedAttachments(paths, session: session, expected: expected)
  }
}

extension NativeApp {
  func showAttachmentLinkEditor(at path: [Int], session: Session) {
    if let context = try? attachmentLinkContext(at: path, session: session) { showContextLinkEditor(context) }
  }

  func editAttachmentLink(at path: [Int], name: String, reference: String, session: Session) throws {
    try editContextLink(attachmentLinkContext(at: path, session: session), name: name, destination: reference)
  }
}
