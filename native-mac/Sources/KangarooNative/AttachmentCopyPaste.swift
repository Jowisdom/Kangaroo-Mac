import AppKit
import KangarooCore

extension NativeApp {
  static let v3SliceType = NSPasteboard.PasteboardType("application/x-kangaroo-slice+json")

  static func canPasteDocument(from board: NSPasteboard = .editorClipboard) -> Bool {
    board.availableType(from: [richClipboardType, v3SliceType, .fileURL, .string,
      .html, .rtf, .rtfd, .init("text/markdown"), .init("net.daringfireball.markdown"), .init("public.markdown")]) != nil
      || board.editorImageType != nil
  }

  func canPasteAttachmentCopy(from board: NSPasteboard = .editorClipboard) -> Bool {
    guard board.availableType(from: [Self.v3SliceType, Self.richClipboardType]) != nil,
      let session = current, !session.isUntitled, session.store.warning == nil,
      !session.store.isMarkdownFile, calendarWorkspace == nil else { return false }
    // Use the small interoperability slice for validation, without decoding attachment bytes.
    let nodes: [JSONValue]
    if let data = board.data(forType: Self.v3SliceType) {
      guard let wire = try? JSONDecoder().decode(JSONValue.self, from: data),
        wire["operation"].string == "copy", wire["bundlePath"].string == session.store.url.path,
        ["attachments", "links", "images"].contains(where: { !wire[$0].object.isEmpty })
      else { return false }
      nodes = wire["slice"]["content"].array
    } else {
      guard let data = board.data(forType: Self.richClipboardType),
        let payload = try? JSONDecoder().decode(RichClipboard.self, from: data),
        payload.version == 1, payload.isCut != true, payload.sourceBundle == session.store.url.path
      else { return false }
      nodes = payload.slice.content
    }
    return (try? DocumentAssets.references(in: nodes).isEmpty) == false
  }

  func attachmentCopyItem() -> NSMenuItem {
    let item = NSMenuItem(title: NativeLanguage.text("粘贴为副本"), action: #selector(pasteAttachmentCopy(_:)),
      keyEquivalent: "v")
    item.target = self
    item.keyEquivalentModifierMask = [.command, .shift]
    return item
  }

  func installPasteItems(in menu: NSMenu) {
    guard !menu.items.contains(where: { $0.action == #selector(pasteAttachmentCopy(_:)) }) else { return }
    let existing = menu.items.firstIndex { $0.action == #selector(NSText.paste(_:)) }
    let paste = existing.map { menu.items[$0] } ?? menu.addItem(
      withTitle: NativeLanguage.text("粘贴"), action: #selector(pasteIntoDocument(_:)), keyEquivalent: "v")
    paste.title = NativeLanguage.text("粘贴")
    paste.action = #selector(pasteIntoDocument(_:))
    paste.target = self
    paste.keyEquivalent = "v"
    paste.keyEquivalentModifierMask = [.command]
    menu.insertItem(attachmentCopyItem(), at: menu.index(of: paste) + 1)
  }

  func attachmentCopyContextMenu() -> NSMenu {
    let menu = NSMenu()
    installPasteItems(in: menu)
    return menu
  }

  @objc func pasteIntoDocument(_ sender: Any?) {
    guard calendarWorkspace == nil, activeFieldEditor == nil else { return }
    _ = pasteDocument()
  }

  @objc func editSelectedAttachmentLink(_ sender: Any?) {
    guard let path = selectedMediaPath, let session = current, session.store.warning == nil else { return }
    showAttachmentLinkEditor(at: path, session: session)
  }

  @objc func pasteAttachmentCopy(_ sender: Any?) {
    guard canPasteAttachmentCopy() else { return }
    guard let session = current, !session.isUntitled else { show(BundleFailure("请先打开文档。")); return }
    focused?.unmarkText()
    let document = session.document
    let caret = selection()
    let clipboardChange = NSPasteboard.editorClipboard.changeCount
    performAfterAutomaticSaves { [weak self] in
      guard let self, self.calendarWorkspace == nil, self.current === session else { return }
      do {
        guard session.document == document, self.selection() == caret,
          NSPasteboard.editorClipboard.changeCount == clipboardChange else {
          throw BundleFailure("插入位置或剪贴板已更改，请重新粘贴。")
        }
        try self.pasteAttachmentCopy(from: .editorClipboard, session: session)
      } catch { self.show(BundleFailure("粘贴附件副本失败: " + error.localizedDescription)) }
    }
  }

  func clipboardPayload(_ board: NSPasteboard, attachmentCopy: Bool = false) throws -> RichClipboard? {
    if let data = board.data(forType: Self.richClipboardType) {
      let payload = try JSONDecoder().decode(RichClipboard.self, from: data)
      guard payload.version == 1 else { throw BundleFailure("无法读取剪贴板中的文档片段。") }
      if !attachmentCopy { try payload.slice.validateClipboardDepth() }
      return payload
    }
    guard let data = board.data(forType: Self.v3SliceType) else {
      return nil
    }
    let wire = try JSONDecoder().decode(JSONValue.self, from: data)
    if attachmentCopy && wire["operation"].string != "copy" {
      throw BundleFailure("请使用复制操作，再粘贴为副本。")
    }
    if attachmentCopy && !["attachments", "links", "images"].contains(where: { !wire[$0].object.isEmpty }) {
      throw BundleFailure("复制的内容不包含附件。")
    }
    guard case .array(let nodes) = wire["slice"]["content"] else {
      throw BundleFailure("无法插入复制的内容。")
    }
    let sourceRoot = URL(fileURLWithPath: wire["bundlePath"].string).standardizedFileURL
    var locations = [String: String]()
    for key in ["images", "links", "attachments"] {
      for (reference, entry) in wire[key].object {
        let name = entry.string.isEmpty ? entry["absolutePath"].string : entry.string
        guard name.hasPrefix("/") else { continue }
        let absolute = URL(fileURLWithPath: name).standardizedFileURL
        guard absolute.path.hasPrefix(sourceRoot.path + "/") else { continue }
        let relative = String(absolute.path.dropFirst(sourceRoot.path.count + 1))
        let encoded = DocumentAssets.encodedPath(relative)
        if (try? DocumentAssets.relativePath(encoded)) != nil { locations[reference] = encoded }
      }
    }
    let normalized = try DocumentAssets.map(nodes, regenerateNodeIDs: false) { locations[$0] ?? $0 }
    let slice = DocumentSlice(content: normalized, openStart: wire["slice"]["openStart"].int,
      openEnd: wire["slice"]["openEnd"].int)
    try slice.validateClipboardDepth()
    let source = wire["bundlePath"].string
    var tree = AssetTree()
    if !attachmentCopy, !(try DocumentAssets.references(in: normalized)).isEmpty {
      guard source.hasPrefix("/"), ["kangaroo", "textbundle"].contains(sourceRoot.pathExtension.lowercased()) else {
        throw BundleFailure("无法找到附件所属的文档。")
      }
      let open = sessions.first { $0.store.url.standardizedFileURL == sourceRoot }
      if open == nil {
        let manifest = try BundleStore.safeURL(sourceRoot.pathExtension.lowercased() == "kangaroo"
          ? "manifest.json" : "info.json", in: sourceRoot)
        guard FileManager.default.fileExists(atPath: manifest.path) else {
          throw BundleFailure("无法找到附件所属的文档。")
        }
      }
      tree = try DocumentAssets.captureTree(normalized, root: open?.store.resourceRoot ?? sourceRoot,
        staged: open?.stagedTree ?? AssetTree())
    }
    return RichClipboard(version: 1, sourceBundle: source, slice: slice,
      isCut: wire["operation"].string == "cut", assets: tree.files, directories: tree.directories)
  }

  private func attachmentCopyInsertion(in session: Session) throws -> (JSONValue, DocumentSelection) {
    var document = session.document
    if let selection = selectedTableCells, let context = selectedTableContext(),
      let head = context.grid.cell(row: selection.head?.row ?? selection.rows.upperBound,
        column: selection.head?.column ?? selection.columns.upperBound) {
      for cell in context.grid.cells where selection.rows.contains(cell.row)
        && selection.columns.contains(cell.column) && (cell.row != head.row || cell.childIndex != head.childIndex) {
        var node = cell.node
        node["content"] = .array([.paragraph()])
        document.replace(at: selection.path + [cell.row, cell.childIndex], with: node)
      }
      let start = try DocumentModel.position(in: document, path: selection.path + [head.row, head.childIndex], offset: 0)
      return (document, DocumentSelection(anchor: start, head: start + DocumentModel.contentSize(head.node)))
    }
    guard let range = documentPasteRange() else { throw BundleFailure("无法插入复制的内容。") }
    return (document, range)
  }

  func pasteAttachmentCopy(from board: NSPasteboard, session: Session) throws {
    guard current === session, !session.isUntitled else { throw BundleFailure("请先打开文档。") }
    if let warning = session.store.warning { throw BundleFailure(warning) }
    try requireAutomaticSaveFinished(session)
    guard let payload = try clipboardPayload(board, attachmentCopy: true) else {
      throw BundleFailure("请先在正文中复制包含附件的内容。")
    }
    guard payload.isCut != true else { throw BundleFailure("请使用复制操作，再粘贴为副本。") }
    var slice = payload.slice
    func depth(_ node: JSONValue?, first: Bool) -> Int {
      guard let node, DocumentModel.isTextBlock(node) || !node.children.isEmpty else { return 0 }
      return 1 + depth(first ? node.children.first : node.children.last, first: first)
    }
    guard slice.openStart >= 0 && slice.openEnd >= 0 else { throw BundleFailure("无法插入复制的内容。") }
    slice.openStart = min(slice.openStart, depth(slice.content.first, first: true))
    slice.openEnd = min(slice.openEnd, depth(slice.content.last, first: false))
    let (document, range) = try attachmentCopyInsertion(in: session)
    let sourceRoot = URL(fileURLWithPath: payload.sourceBundle).standardizedFileURL
    let sourceSession = sessions.first { $0.store.url.standardizedFileURL == sourceRoot }
    let snapshot = AssetTree(files: payload.assets ?? [:], directories: payload.directories ?? [])
    var copies = AssetTree()
    var occupied = session.stagedTree
    var destinations = [String: String]()
    var clipboardAttrs = [String: JSONValue]()
    var containsMedia = false
    func collect(_ node: JSONValue) {
      if ["image", "kangarooAttachment", "kangarooPdf", "kangarooVideo"].contains(node.type) { containsMedia = true }
      if let path = try? DocumentAssets.relativePath(node["attrs"]["href"].string) {
        clipboardAttrs[path] = node["attrs"]
      }
      node.children.forEach(collect)
    }
    slice.content.forEach(collect)
    slice.content = try DocumentAssets.map(slice.content, regenerateNodeIDs: false, copiedReference: { reference in
      (try? DocumentAssets.relativePath(reference)).map { destinations[$0] != nil } ?? false
    }) { reference in
      guard let path = try DocumentAssets.relativePath(reference) else { return reference }
      if let target = destinations[path] { return DocumentAssets.encodedPath(target) }
      guard payload.sourceBundle.hasPrefix("/"), ["kangaroo", "textbundle"].contains(sourceRoot.pathExtension.lowercased()) else {
        throw BundleFailure("无法找到附件所属的文档。")
      }
      let source: AssetTree
      if let staged = sourceSession?.stagedTree, staged.files[path] != nil || staged.directories.contains(path) {
        source = staged.subtree(path)
      } else {
        var file: URL?
        for prefix in ["", ".kangaroo-session-history/", ".kangaroo-recovery/", "recovery/", ".kangaroo-recoery/"] {
          let candidate = try BundleStore.safeURL(prefix + path, in: sourceRoot)
          if FileManager.default.fileExists(atPath: candidate.path) { file = candidate; break }
        }
        if let file {
          source = try AssetTree.read(file, as: path)
        } else if (payload.snapshotOnlyPaths?.contains(path) ?? true)
          && (snapshot.files[path] != nil || snapshot.directories.contains(path)) {
          source = snapshot.subtree(path)
        } else { throw BundleFailure("找不到附件：" + path) }
      }
      let target = try AttachmentNames.unique(filename: (path as NSString).lastPathComponent,
        root: session.store.url, staged: occupied.files, directories: occupied.directories,
        image: !source.directories.contains(path) && AttachmentNames.isImageFilename(path))
      let tree = source.remapped(from: path, to: target)
      try copies.merge(tree)
      try occupied.merge(tree)
      destinations[path] = target
      return DocumentAssets.encodedPath(target)
    }
    guard !destinations.isEmpty else {
      throw BundleFailure(containsMedia ? "复制的内容不包含可复制的本地附件。" : "复制的内容不包含附件。")
    }
    let targets = Set(destinations.values)
    let attrsByTarget = Dictionary(uniqueKeysWithValues: destinations.compactMap { source, target in
      clipboardAttrs[source].map { (target, $0) }
    })
    let apply = { (nodes: [JSONValue]) in
      try DocumentModel.replaceRange(document, from: range.from, to: range.to,
        with: DocumentSlice(content: nodes, openStart: slice.openStart, openEnd: slice.openEnd))
    }
    _ = try apply(slice.content)
    try publishAttachmentPaste(paths: Array(targets), tree: copies, session: session) {
      func stamp(_ node: JSONValue) throws -> JSONValue {
        var result = node
        if ["kangarooAttachment", "kangarooPdf", "kangarooVideo"].contains(node.type),
          let path = try DocumentAssets.relativePath(node["attrs"]["href"].string), targets.contains(path) {
          result["attrs"]["label"] = .string((path as NSString).lastPathComponent)
          let info = try FileManager.default.attributesOfItem(atPath: session.store.url.appendingPathComponent(path).path)
          if let device = info[.systemNumber], let inode = info[.systemFileNumber] {
            let identity = "\(device):\(inode)"
            result["attrs"]["identity"] = .string(identity)
            let attrs = attrsByTarget[path] ?? node["attrs"]
            let title = attrs["title"].string.isEmpty ? node["attrs"]["title"].string : attrs["title"].string
            var width: Int?
            if node.type == "kangarooPdf" {
              let value = attrs["width"] == .null ? node["attrs"]["width"] : attrs["width"]
              let pdfWidth = value == .null ? 560 : max(260, min(1600, value.int))
              width = pdfWidth
              result["attrs"]["width"] = .number(Decimal(pdfWidth))
            }
            result["attrs"]["title"] = .string(AttachmentReferences.titleForFile(title, identity: identity, width: width))
          }
        }
        if !node.children.isEmpty { result["content"] = .array(try node.children.map(stamp)) }
        return result
      }
      let fitted = try apply(slice.content.map(stamp))
      var used = Set<String>()
      let prefixes = ["taskItem": "task", "image": "img", "kangarooAttachment": "att",
        "kangarooVideo": "video", "kangarooPdf": "pdf"]
      func identify(_ node: JSONValue) -> JSONValue {
        var result = node
        if let prefix = prefixes[node.type] {
          let id = node["attrs"]["id"].string
          if id.isEmpty || !used.insert(prefix + ":" + id).inserted {
            let replacement = prefix + "-" + UUID().uuidString.lowercased()
            result["attrs"]["id"] = .string(replacement)
            used.insert(prefix + ":" + replacement)
          }
        }
        if !node.children.isEmpty { result["content"] = .array(node.children.map(identify)) }
        return result
      }
      return (identify(fitted.document), fitted.caret)
    }
  }
}

private extension DocumentSlice {
  func validateClipboardDepth() throws {
    func valid(_ depth: Int, first: Bool) -> Bool {
      guard (0...512).contains(depth) else { return false }
      var children = content
      for _ in 0..<depth {
        guard let node = first ? children.first : children.last,
          DocumentModel.isTextBlock(node) || !node.children.isEmpty else { return false }
        children = node.children
      }
      return true
    }
    guard !content.isEmpty, valid(openStart, first: true), valid(openEnd, first: false) else {
      throw BundleFailure("无法读取剪贴板中的文档片段。")
    }
  }
}
