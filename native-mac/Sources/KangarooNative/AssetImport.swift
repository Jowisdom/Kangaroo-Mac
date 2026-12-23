import AppKit
import KangarooCore
import UniformTypeIdentifiers

extension NativeApp {
  @objc func importAttachments() {
    guard let session = current, session.store.warning == nil else { return }
    focused?.unmarkText()
    let document = session.document
    let position = previewAssetPickerInsertion()
    defer { editorScroll.showInsertionIndicator(nil) }
    let panel = NSOpenPanel()
    panel.title = NativeLanguage.text("插入附件")
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = true
    guard panel.runModal() == .OK, current === session, session.document == document else { return }
    beginAssetImport(panel.urls, at: position)
  }

  func importFiles(_ urls: [URL], at position: Int? = nil, isDrop: Bool = false) throws {
    guard let session = current, session.store.warning == nil else { return }
    let imported = try Self.readAssetImports(
      urls, root: session.store.resourceRoot, staged: session.stagedTree)
    try insertImportedAssets(imported.items, assets: imported.assets, session: session, at: position, isDrop: isDrop)
  }

  /// Return true only if this pasteboard contained an asset type handled here.
  @discardableResult func importPasteboardAssets(_ pasteboard: NSPasteboard, at position: Int? = nil, isDrop: Bool = false) -> Bool {
    do {
      if let session = current, let data = pasteboard.data(forType: SidebarAttachmentDrag.type),
        let drag = try? JSONDecoder().decode(SidebarAttachmentDrag.self, from: data), drag.tabID == session.tabID {
        let url = try existingAttachment(drag.path, session: session)
        let directory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let asset = ImportedAsset(name: url.lastPathComponent, path: drag.path, directory: directory,
          image: !directory && AttachmentNames.isImageFilename(drag.path))
        try insertImportedAssets([asset], assets: session.stagedTree, session: session, at: position, isDrop: isDrop)
        return true
      }
      let sources = try DroppedFile.read(pasteboard, allowPromises: isDrop)
      if !sources.isEmpty {
        let urls = sources.compactMap { item -> URL? in
          if case .local(let url) = item { return url }
          return nil
        }
        if urls.count != sources.count || urls.contains(where: {
          (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }) {
          return beginDroppedFiles(sources, at: position, isDrop: isDrop)
        }
        try importFiles(urls, at: position, isDrop: isDrop)
        return true
      }
      if let png = pasteboard.data(forType: .png), NSImage(data: png) != nil {
        try insertAssets([("粘贴图片.png", png)], images: true, at: position, isDrop: isDrop)
        return true
      }
      if let type = pasteboard.availableType(from: [.tiff]) ?? pasteboard.editorImageType,
        let data = pasteboard.data(forType: type), let bitmap = NSBitmapImageRep(data: data),
        let png = bitmap.representation(using: .png, properties: [:])
      {
        try insertAssets([("粘贴图片.png", png)], images: true, at: position, isDrop: isDrop)
        return true
      }
      return false
    } catch {
      show(error)
      return true
    }
  }

  func insertAssets(_ files: [(String, Data)], images: Bool = false, at position: Int? = nil, isDrop: Bool = false) throws {
    guard !files.isEmpty, let session = current, session.store.warning == nil else { return }
    var assets = session.stagedTree
    var imported: [ImportedAsset] = []
    for (name, bytes) in files {
      let path =
        try images
        ? AttachmentNames.image(
          root: session.store.resourceRoot, staged: assets.files, directories: assets.directories)
        : DocumentAssets.uniquePath(
          filename: name, root: session.store.resourceRoot, staged: assets.files,
          directories: assets.directories)
      assets.files[path] = bytes
      imported.append(
        ImportedAsset(
          name: URL(fileURLWithPath: path).lastPathComponent, path: path, directory: false,
          image: images))
    }
    try insertImportedAssets(imported, assets: assets, session: session, at: position, isDrop: isDrop)
  }

  func importedNode(_ item: ImportedAsset, assets: AssetTree, session: Session) throws -> JSONValue {
      let name = item.name
      let path = item.path
      let fileType =
        item.directory ? nil : UTType(filenameExtension: URL(fileURLWithPath: name).pathExtension)
      let bytes = assets.files[path]
      var image = item.image
      if !image, fileType?.conforms(to: .image) == true {
        if let bytes {
          image = NSImage(data: bytes) != nil
        } else {
          image = NSImage(contentsOf: try BundleStore.safeURL(path, in: session.store.resourceRoot)) != nil
        }
      }
      let type =
        image
        ? "image"
        : fileType?.conforms(to: .pdf) == true
          ? "kangarooPdf"
          : fileType?.conforms(to: .movie) == true ? "kangarooVideo" : "kangarooAttachment"
      var attrs: JSONValue = .object([
        image ? "src" : "href": .string(DocumentAssets.encodedPath(path))
      ])
      attrs["id"] = .string(UUID().uuidString.lowercased())
      if image {
        attrs["alt"] = .string(name)
      } else {
        attrs["label"] = .string(name)
        attrs["width"] = .number(560)
        if item.directory { attrs["isDirectory"] = .bool(true) }
      }
      return .object(["type": .string(type), "attrs": attrs])
    }

  func insertImportedAssets(
    _ imported: [ImportedAsset], assets: AssetTree, session: Session, at position: Int? = nil, isDrop: Bool = false
  ) throws
  {
    guard !imported.isEmpty, current === session, session.store.warning == nil else { return }
    let before = selection()
    var range =
      position.map { DocumentSelection(anchor: $0, head: $0) } ?? activeDocumentRange()
      ?? DocumentSelection(
        anchor: DocumentModel.contentSize(session.document),
        head: DocumentModel.contentSize(session.document))
    if session.document == .emptyDocument {
      range = DocumentSelection(anchor: 0, head: DocumentModel.contentSize(session.document))
    }
    var nodes = try imported.map { try importedNode($0, assets: assets, session: session) }
    nodes.append(.paragraph())
    let edit = try DocumentModel.replaceFitted(
      session.document, from: range.from, to: range.to, with: DocumentSlice(content: nodes))
    change(
      edit.document, session: session, rerender: true, afterPosition: edit.caret, undoSelection: before,
      assets: assets.files, directories: assets.directories, preserveViewport: isDrop)
    if isDrop { lastAssetDrop = (viewportRevision, window.lastInteraction) }
  }

  func assetURL(_ reference: String, session: Session) throws -> URL {
    guard let path = try DocumentAssets.relativePath(reference) else {
      throw BundleFailure("附件不是本地文件。")
    }
    if session.attachmentLocations.blocked.contains(path) {
      throw BundleFailure("附件有多个可能的位置，请核对后编辑链接。")
    }
    if session.stagedTree.files[path] != nil || session.stagedTree.directories.contains(path) {
      try session.stagedTree.subtree(path).write(into: session.previewDirectory)
      return try BundleStore.safeURL(path, in: session.previewDirectory)
    }
    return try BundleStore.safeURL(path, in: session.store.resourceRoot)
  }
}
