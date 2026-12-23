import AppKit
import KangarooCore
import UniformTypeIdentifiers

struct AttachmentSidebarEntry: Equatable {
  let path: String
  let title: String
  var nodePath: [Int]?
  let directory: Bool
  let exists: Bool
  let nodeID: String

  var symbol: String {
    if !exists { return "exclamationmark.circle.fill" }
    if directory { return "folder" }
    guard let type = UTType(filenameExtension: (path as NSString).pathExtension) else { return "doc" }
    if type.conforms(to: .image) { return "photo" }
    if type.conforms(to: .movie) { return "film" }
    if type.conforms(to: .audio) { return "waveform" }
    if type.conforms(to: .archive) { return "doc.zipper" }
    return type.conforms(to: .text) || type.conforms(to: .pdf) ? "doc.text" : "doc"
  }

  var key: String {
    // Old bundles may omit IDs, or reuse one on multiple cards.
    if let nodePath { return "reference:\(nodeID):\(nodePath.map(String.init).joined(separator: "."))" }
    return "file:" + path
  }
}

struct AttachmentSidebarContents {
  var referenced: [AttachmentSidebarEntry] = []
  var missing: [AttachmentSidebarEntry] = []
  var unreferenced: [AttachmentSidebarEntry] = []

  init(_ session: Session) {
    let root = session.store.resourceRoot
    let staged = session.stagedTree
    let fm = FileManager.default
    func top(_ path: String) -> String? {
      guard path.hasPrefix("attachments/"), let name = path.split(separator: "/").dropFirst().first,
        !name.hasPrefix("."), name != "images" else { return nil }
      return "attachments/" + name
    }
    func diskKind(_ path: String) -> FileAttributeType? {
      guard let url = try? BundleStore.safeURL(path, in: root) else { return nil }
      let kind = (try? fm.attributesOfItem(atPath: url.path)[.type]) as? FileAttributeType
      return kind == .typeRegular || kind == .typeDirectory ? kind : nil
    }
    var used = Set<String>()
    func use(_ raw: String) {
      if let path = try? DocumentAssets.relativePath(raw), let entry = top(path) { used.insert(entry) }
    }
    func visit(_ node: JSONValue, at nodePath: [Int]) {
      for mark in node["marks"].array where mark.type == "link" { use(mark["attrs"]["href"].string) }
      let attrs = node["attrs"]
      if node.type == "image" { use(attrs["src"].string) }
      if ["kangarooAttachment", "kangarooPdf", "kangarooVideo"].contains(node.type) {
        let href = attrs["href"].string.isEmpty ? attrs["src"].string : attrs["href"].string
        if let path = try? DocumentAssets.relativePath(href), let top = top(path) {
          used.insert(top)
          let kind = diskKind(path)
          let exists = !session.attachmentLocations.blocked.contains(path)
            && (kind != nil || staged.files[path] != nil || staged.directories.contains(path))
          let label = attrs["label"].string.isEmpty ? attrs["title"].string : attrs["label"].string
          let entry = AttachmentSidebarEntry(path: path, title: label.isEmpty ? (path as NSString).lastPathComponent : label,
            nodePath: nodePath, directory: kind == .typeDirectory || staged.directories.contains(path) || attrs["isDirectory"].bool,
            exists: exists, nodeID: attrs["id"].string)
          if exists { referenced.append(entry) } else { missing.append(entry) }
        }
      }
      for (index, child) in node.children.enumerated() { visit(child, at: nodePath + [index]) }
    }
    visit(session.document, at: [])
    if session.store.isMarkdownFile { return }
    let folder = root.appendingPathComponent("attachments", isDirectory: true)
    var candidates = Set<String>()
    if (try? BundleStore.safeURL("attachments", in: root)) != nil {
      candidates.formUnion((try? fm.contentsOfDirectory(atPath: folder.path))?.compactMap { top("attachments/" + $0) } ?? [])
    }
    candidates.formUnion(staged.files.keys.compactMap(top))
    candidates.formUnion(staged.directories.compactMap(top))
    unreferenced = candidates.subtracting(used).compactMap { path in
      let kind = diskKind(path)
      let stagedDirectory = staged.directories.contains(path)
      guard kind != nil || stagedDirectory || staged.files[path] != nil else { return nil }
      return AttachmentSidebarEntry(path: path, title: (path as NSString).lastPathComponent, nodePath: nil,
        directory: kind == .typeDirectory || stagedDirectory, exists: true, nodeID: "")
    }.sorted { a, b in
      if a.directory != b.directory { return a.directory }
      let order = a.title.compare(b.title, locale: Locale(identifier: "zh_Hans_CN"))
      return order == .orderedSame ? a.path < b.path : order == .orderedAscending
    }
  }
}

final class AttachmentDropScrollView: NSScrollView {
  var canImport: (() -> Bool)?
  var onImport: ((NSPasteboard) -> Bool)?
  var showsDropHighlight = false {
    didSet {
      layer?.borderWidth = showsDropHighlight ? 2 : 0
      layer?.borderColor = NativeTheme.color("accent").cgColor
    }
  }
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    showsDropHighlight = canImport?() == true && sender.draggingPasteboard.availableType(from: [NativeMediaCard.moveType]) == nil
      && sender.draggingPasteboard.availableType(from: DroppedFile.fileTypes) != nil
    return showsDropHighlight ? .copy : []
  }
  override func draggingExited(_ sender: (any NSDraggingInfo)?) { showsDropHighlight = false }
  override func draggingEnded(_ sender: any NSDraggingInfo) { showsDropHighlight = false }
  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { !draggingUpdated(sender).isEmpty }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    showsDropHighlight = false
    return canImport?() == true && onImport?(sender.draggingPasteboard) == true
  }
}

struct CachedAttachmentList {
  let stack: NSStackView
  let entries: [AttachmentSidebarEntry]
  let cleanup: FormatToolButton?
  let language: String
}

extension NativeApp {
  // Keep the controls with their original session. A fresh model comparison
  // on activation also catches new, unreferenced files and directory changes.
  func parkAttachmentList(for session: Session) -> CachedAttachmentList? {
    guard attachmentPane.superview != nil, let canvas = attachments.superview else { return nil }
    let rows = attachmentRows
    guard rows.first?.session === session, rows.count <= 256 else { return nil }
    let result = CachedAttachmentList(stack: attachments, entries: rows.compactMap(\.entry),
      cleanup: attachmentCleanupButton, language: NativeLanguage.current)
    attachments.removeFromSuperview()
    attachments = NSStackView()
    configureList(attachments)
    attachments.spacing = result.stack.spacing
    attachments.edgeInsets = result.stack.edgeInsets
    installList(attachments, on: canvas)
    return result
  }

  func updateAttachmentWatcher() {
    let root = current?.store.isMarkdownFile == true ? nil : current?.store.url
    guard attachmentWatchRoot != root else { return }
    attachmentWatcher?.stop()
    attachmentWatcher = nil
    attachmentWatchRoot = root
    guard let root, !NativeRuntime.checking
      || CommandLine.arguments.contains("--attachment-sync-only") else { return }
    attachmentWatcher = WorkspaceWatch(root: root, isRelevant: { path in
      (path == "attachments" || path.hasPrefix("attachments/"))
        && !path.split(separator: "/").contains { $0.hasPrefix(".") }
    }) { [weak self] in
      guard let self, let session = self.current, session.store.url == root else { return }
      if self.attachmentNameEditor != nil {
        self.attachmentSidebarRefreshPending = true
        return
      }
      self.performAfterAutomaticSaves {
        guard self.current === session, session.store.url == root else { return }
        self.refreshAttachmentsFromDisk(session)
      }
    }
  }

  func rebuildAttachmentSidebar(reusing cached: CachedAttachmentList? = nil, repaint: Bool = true) {
    if attachmentNameEditor != nil {
      attachmentSidebarRefreshPending = true
      return
    }
    attachmentSidebarRefreshPending = false
    // Draft attachments affect the close prompt even while the pane is closed.
    let visible = attachmentPane.superview != nil
    defer { if visible && repaint && !rebuilding { paintTheme(skipEditor: true) } }
    let clip = attachmentScroll.contentView
    let priorOffset = clip.bounds.origin
    let previousRow = window.firstResponder as? AttachmentSidebarButton
    attachmentCleanupButton = nil
    clear(attachments)
    attachmentCount.stringValue = ""
    guard let session = current else {
      guard visible else { return }
      addAttachmentSidebarHint("打开文档后可查看附件。")
      return
    }
    guard visible || session.isUntitled else { return }
    let contents = AttachmentSidebarContents(session)
    // A blank draft can contain real files that its document JSON doesn't mention.
    // Keep the close prompt in sync with creation, undo and redo.
    if session.isUntitled {
      let hasFiles = contents.unreferenced.contains { entry in
        FileManager.default.fileExists(atPath: session.store.url.appendingPathComponent(entry.path).path)
      }
      if session.hasDraftAttachments != hasFiles {
        session.hasDraftAttachments = hasFiles
        if !rebuilding { refreshTitle() }
      }
    }
    guard visible else { return }
    let count = contents.referenced.count + contents.missing.count + contents.unreferenced.count
    attachmentCount.stringValue = count == 0 ? "" : String(count)
    if let cached, cached.language == NativeLanguage.current, let canvas = attachments.superview,
      cached.entries == contents.referenced + contents.missing + contents.unreferenced {
      attachments.removeFromSuperview()
      attachments = cached.stack
      installList(attachments, on: canvas)
      attachmentCleanupButton = cached.cleanup
      syncAttachmentSidebarSelection()
      return
    }
    if count == 0 {
      addAttachmentSidebarHint("暂无附件",
        detail: session.store.isMarkdownFile ? NativeLanguage.text("请将文件拖到正文中添加附件。")
          : session.store.warning == nil ? NativeLanguage.text("拖入文件，或在右上角新建或导入。") : nil)
    }
    addAttachmentSidebarSection("文档引用", entries: contents.referenced, session: session)
    addAttachmentSidebarSection("缺失附件", entries: contents.missing, session: session)
    addAttachmentSidebarSection("未引用附件", entries: contents.unreferenced, session: session,
      canClean: session.store.warning == nil)
    syncAttachmentSidebarSelection()
    if let previousRow, let row = attachmentRows.first(where: { $0.entry?.key == previousRow.entry?.key }) {
      window.makeFirstResponder(row)
    }
    if !rebuilding, attachmentScroll.window != nil {
      attachmentScroll.layoutSubtreeIfNeeded()
      clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: priorOffset, size: clip.bounds.size)).origin)
      attachmentScroll.reflectScrolledClipView(clip)
    }
  }

  private func addAttachmentSidebarSection(_ title: String, entries: [AttachmentSidebarEntry],
    session: Session, canClean: Bool = false
  ) {
    guard !entries.isEmpty else { return }
    let header = stack(.horizontal)
    header.identifier = .init("attachment-section")
    header.alignment = .centerY
    header.spacing = 3
    header.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)

    let heading = sidebarHeading(title)
    heading.identifier = .init("theme-muted")
    heading.font = .systemFont(ofSize: 11, weight: .semibold)
    let countText = NativeLanguage.current == "en"
      ? (entries.count == 1 ? ", 1 item" : ", \(entries.count) items") : "，\(entries.count) 项"
    heading.setAccessibilityLabel(heading.stringValue + countText)
    header.addArrangedSubview(heading)
    header.addArrangedSubview(NSView())
    if canClean {
      let cleanup = chromeButton("清理当前文档未引用附件", symbol: "trash",
        action: #selector(cleanUnreferencedAttachments), side: 24)
      attachmentCleanupButton = cleanup
      header.addArrangedSubview(cleanup)
    }
    let count = sidebarEmptyLabel(String(entries.count))
    count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    count.setAccessibilityElement(false)
    header.addArrangedSubview(count)

    if let previous = attachments.arrangedSubviews.last {
      attachments.setCustomSpacing(5, after: previous)
      header.addChromeSeparator(.top)
    }
    addAttachmentSidebarView(header)
    header.heightAnchor.constraint(equalToConstant: 24).isActive = true
    for entry in entries {
      let row = AttachmentSidebarButton(title: entry.title, target: nil, action: nil)
      row.configure(entry, owner: self, session: session)
      addSidebarRow(row, symbol: entry.symbol, height: 27, in: attachments)
      if !entry.exists {
        row.setAccessibilityLabel(entry.title + (NativeLanguage.current == "en" ? ", missing attachment" : "，附件缺失"))
      }
    }
  }

  private func addAttachmentSidebarHint(_ title: String, detail: String? = nil) {
    let hint = stack(.vertical)
    hint.edgeInsets = NSEdgeInsets(top: 12, left: 6, bottom: 6, right: 6)
    hint.spacing = 5
    let label = NSTextField(wrappingLabelWithString: NativeLanguage.text(title))
    label.font = .systemFont(ofSize: 12, weight: .medium)
    let detailLabel = detail.map {
      let field = NSTextField(wrappingLabelWithString: $0)
      field.identifier = .init("theme-muted")
      field.font = .systemFont(ofSize: 11)
      return field
    }
    addAttachmentSidebarView(hint)
    for field in [label, detailLabel].compactMap({ $0 }) {
      hint.addArrangedSubview(field)
      field.widthAnchor.constraint(equalTo: hint.widthAnchor,
        constant: -hint.edgeInsets.left - hint.edgeInsets.right).isActive = true
    }
  }

  private func addAttachmentSidebarView(_ view: NSView) {
    attachments.addArrangedSubview(view)
    view.widthAnchor.constraint(equalTo: attachments.widthAnchor,
      constant: -attachments.edgeInsets.left - attachments.edgeInsets.right).isActive = true
  }

  var attachmentRows: [AttachmentSidebarButton] { attachments.arrangedSubviews.compactMap { $0 as? AttachmentSidebarButton } }

  func syncAttachmentSidebarSelection() {
    for row in attachmentRows {
      guard let entry = row.entry else { continue }
      let selected = entry.nodePath.map { $0 == selectedMediaPath } ?? (current?.attachmentSelectedKey == entry.key)
      row.state = selected ? .on : .off
      row.needsDisplay = true
    }
  }

  func selectAttachmentRow(_ row: AttachmentSidebarButton) {
    guard let session = current, row.session === session, let entry = row.entry else { return }
    if let path = entry.nodePath, let card = mediaViews.first(where: { $0.path == path }) {
      selectMedia(path)
      layoutAttachmentTarget(card)
    } else if entry.nodePath == nil {
      // The last editor selection is retained as the destination for Insert.
      session.attachmentSelectedKey = entry.key
      for candidate in attachmentRows {
        candidate.state = candidate === row ? .on : .off
        candidate.needsDisplay = true
      }
      window.makeFirstResponder(row)
    } else if let path = entry.nodePath,
      let position = try? DocumentModel.position(in: session.document, path: path, offset: 0) {
      restoreSelection(point(for: position))
      row.state = .on
      row.needsDisplay = true
    }
  }

  private func layoutAttachmentTarget(_ card: NativeMediaCard) {
    window.contentView?.layoutSubtreeIfNeeded()
    card.scrollToVisible(card.bounds)
  }

  func existingAttachment(_ path: String, session: Session) throws -> URL {
    let url = try assetURL(DocumentAssets.encodedPath(path), session: session)
    guard FileManager.default.fileExists(atPath: url.path) else { throw BundleFailure("附件已移动或不存在。") }
    return url
  }

  func insertExistingAttachment(_ entry: AttachmentSidebarEntry, session: Session) throws {
    _ = try existingAttachment(entry.path, session: session)
    let asset = ImportedAsset(name: (entry.path as NSString).lastPathComponent, path: entry.path,
      directory: entry.directory, image: !entry.directory && AttachmentNames.isImageFilename(entry.path))
    defer { editorScroll.showInsertionIndicator(nil) }
    try insertImportedAssets([asset], assets: session.stagedTree, session: session, at: previewAssetPickerInsertion())
  }

  func acceptAttachmentSidebarDrop(_ pasteboard: NSPasteboard) -> Bool {
    guard pasteboard.availableType(from: [NativeMediaCard.moveType]) == nil else { return false }
    if let session = current, let payload = pasteboard.data(forType: SidebarAttachmentDrag.type),
      let drag = try? JSONDecoder().decode(SidebarAttachmentDrag.self, from: payload), drag.tabID == session.tabID {
      return false
    }
    do {
      return beginDroppedFiles(try DroppedFile.read(pasteboard, allowPromises: true), unreferenced: true, isDrop: true)
    } catch { show(error); return false }
  }

  func newAttachmentPath(_ name: String, session: Session) throws -> String {
    let path = try AttachmentRename.destination(for: "attachments/Untitled.txt", name: name)
    let filename = (path as NSString).lastPathComponent
    guard !filename.hasPrefix("."), filename.lowercased() != "images", !filename.contains(":") else {
      throw BundleFailure(NativeLanguage.current == "en"
        ? "Choose a visible filename without a colon. The images folder is reserved."
        : "文件名不能以点开头、包含冒号或使用保留名称 images。")
    }
    // Reserve missing links too, so a new file never replaces a missing attachment.
    let staged = session.stagedTree
    let references = try DocumentAssets.references(in: session.document.children, allowExternal: true)
    return try DocumentAssets.uniquePath(filename: filename, root: session.store.url,
      staged: staged.files, directories: staged.directories.union(references))
  }

  @objc func newAttachmentFile() {
    guard let session = current, session.store.warning == nil, !session.store.isMarkdownFile,
      attachmentPane.superview != nil else { return }
    if let editor = attachmentNameEditor {
      editor.field.selectText(nil)
      return
    }
    focused?.unmarkText()
    let root = session.store.url
    let name: String
    do {
      let path = try newAttachmentPath(NativeLanguage.text("未命名.txt"), session: session)
      name = (path as NSString).lastPathComponent
    } catch { show(error); return }
    let emptyHint = attachmentRows.isEmpty ? attachments.arrangedSubviews.first : nil
    emptyHint?.isHidden = true
    let form = stack(.vertical)
    form.edgeInsets = NSEdgeInsets(top: 5, left: 0, bottom: 4, right: 4)
    form.spacing = 3
    addAttachmentSidebarView(form)
    let row = SidebarRowButton(title: "", target: nil, action: nil)
    addSidebarRow(row, symbol: "doc.text", height: 28, in: form)
    row.contentTintColor = NativeTheme.color("accent")
    let hint = sidebarEmptyLabel("回车创建 · Esc 取消")
    hint.font = .systemFont(ofSize: 11)
    hint.textColor = NativeTheme.color("right-text-soft")
    form.addArrangedSubview(hint)
    form.alignment = .trailing
    window.contentView?.layoutSubtreeIfNeeded()
    form.scrollToVisible(form.bounds)
    attachmentNameEditor = AttachmentNameEditor(label: row, name: name, leadingInset: 26,
      removeDraft: {
        form.removeFromSuperview()
        emptyHint?.isHidden = false
      }, commit: { [weak self] name in
        guard let self, let editor = self.attachmentNameEditor else { return }
        self.performAfterAutomaticSaves {
          guard self.attachmentNameEditor === editor, self.current === session,
            session.store.url == root, session.store.warning == nil, !session.store.isMarkdownFile else { return }
          do {
            let path = try self.newAttachmentPath(name, session: session)
            try self.publishUnreferencedAttachments([path], tree: AssetTree(files: [path: Data()]),
              session: session, action: NativeLanguage.text("新建附件"))
            editor.dismiss()
            self.attachmentNameEditor = nil
            self.refreshAttachmentsFromDisk(session)
            if let created = self.attachmentRows.first(where: { $0.entry?.path == path }) {
              self.selectAttachmentRow(created)
              self.window.contentView?.layoutSubtreeIfNeeded()
              created.scrollToVisible(created.bounds)
            }
          } catch {
            self.show(error)
            editor.submitting = false
            editor.field.selectText(nil)
          }
        }
      }, cancel: { [weak self] in
        guard let self else { return }
        self.attachmentNameEditor?.dismiss()
        self.attachmentNameEditor = nil
        if self.attachmentSidebarRefreshPending { self.refreshAttachmentsFromDisk(session) }
      })
    attachmentNameEditor?.field.setAccessibilityLabel(NativeLanguage.text("新建附件"))
    attachmentNameEditor?.field.setAccessibilityHelp(hint.stringValue)
  }

  @objc func pickUnreferencedAttachments() {
    guard let session = current, session.store.warning == nil else { return }
    let panel = NSOpenPanel()
    panel.title = NativeLanguage.text("添加未引用附件")
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    guard panel.runModal() == .OK, current === session else { return }
    _ = beginAssetImport(panel.urls, unreferenced: true)
  }
}
