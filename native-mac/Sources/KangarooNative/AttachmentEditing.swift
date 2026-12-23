import AppKit
import KangarooCore

// Keep a single file item for Finder. Only decode the image if a destination
// asks for pixels instead of the file (including when dragging from the sidebar).
private final class DragImageProvider: NSObject, NSPasteboardItemDataProvider {
  let url: URL
  init(_ url: URL) { self.url = url }
  func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
    provideDataForType type: NSPasteboard.PasteboardType) {
    if type == .tiff, let data = NSImage(contentsOf: url)?.tiffRepresentation {
      item.setData(data, forType: type)
    }
  }
}

extension NSPasteboardItem {
  func setDraggedAttachment(_ url: URL, image: Bool) {
    setString(url.absoluteString, forType: .fileURL)
    if image { setDataProvider(DragImageProvider(url), forTypes: [.tiff]) }
  }
}

struct SidebarAttachmentDrag: Codable {
  static let type = NSPasteboard.PasteboardType("com.wisdom.kangaroo.attachment-reference")
  let tabID: String
  let path: String
}

final class AttachmentSidebarButton: SidebarRowButton, NSDraggingSource {
  weak var owner: NativeApp?
  weak var session: Session?
  private(set) var entry: AttachmentSidebarEntry?
  override var acceptsFirstResponder: Bool { true }
  override var rowTextColor: NSColor {
    NativeTheme.color(entry?.exists == false ? "right-text-soft" : "right-text")
  }
  override var rowSymbolColor: NSColor {
    guard entry?.exists == false else { return super.rowSymbolColor }
    return NativeTheme.current.isDark ? .systemOrange : NSColor(srgbRed: 0.55, green: 0.31, blue: 0.11, alpha: 1)
  }
  var canRename: Bool { entry?.exists == true && session?.store.warning == nil }

  func configure(_ entry: AttachmentSidebarEntry, owner: NativeApp, session: Session) {
    self.entry = entry
    self.owner = owner
    self.session = session
    self.target = self
    action = #selector(selectRow)
    identifier = .init(DocumentAssets.encodedPath(entry.path))
    toolTip = entry.path
  }
  func shiftReference(startingAt index: Int, by delta: Int) {
    guard let first = entry?.nodePath?.first, first >= index else { return }
    entry?.nodePath?[0] = first + delta
  }

  @objc private func selectRow() { owner?.selectAttachmentRow(self) }
  private func withCurrent(_ action: (NativeApp, Session, AttachmentSidebarEntry) throws -> Void) {
    guard let owner, let session, owner.current === session, let entry,
      owner.attachmentRows.contains(where: { $0 === self }) else { return }
    do { try action(owner, session, entry) } catch { owner.show(error) }
  }
  @objc func deleteAttachmentFile() {
    if canRename { withCurrent { $0.requestAttachmentDeletion($2.path, session: $1) } }
  }
  @objc func renameAttachment() {
    if canRename { withCurrent { $0.beginAttachmentRename($2.path, session: $1, label: self) } }
  }
  @objc func preview() { withCurrent { $0.previewAsset(DocumentAssets.encodedPath($2.path), title: $2.title, session: $1) } }
  @objc func openFile() { withCurrent { try $0.dispatchLinkSystemAction(.open($0.existingAttachment($2.path, session: $1))) } }
  @objc func revealFile() { withCurrent { try $0.dispatchLinkSystemAction(.reveal($0.existingAttachment($2.path, session: $1))) } }
  @objc func copy(_ sender: Any?) {
    withCurrent { try $0.copyAttachmentFile($2, session: $1) }
  }
  @objc func duplicate() {
    if canRename { withCurrent { $0.requestAttachmentDuplicate($2.path, session: $1) } }
  }
  @objc func insert() {
    if canRename { withCurrent { try $0.insertExistingAttachment($2, session: $1) } }
  }
  @objc func remove() {
    if let path = entry?.nodePath {
      withCurrent { owner, session, _ in
        guard session.store.warning == nil else { return }
        owner.removeAttachmentReference(at: path)
      }
    } else { deleteAttachmentFile() }
  }
  @objc func editMissingLink() {
    withCurrent { owner, session, entry in
      if let path = entry.nodePath, session.store.warning == nil {
        owner.showAttachmentLinkEditor(at: path, session: session)
      }
    }
  }
  func attachmentMenu() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    func add(_ title: String, _ action: Selector, _ enabled: Bool, _ key: String = "") {
      let item = menu.addItem(withTitle: NativeLanguage.text(title), action: action, keyEquivalent: key)
      item.target = self
      item.isEnabled = enabled
      if key == " " { item.keyEquivalentModifierMask = [] }
    }
    if entry?.exists == true {
      add("预览", #selector(preview), true, " ")
      add("打开", #selector(openFile), true)
      add("在访达中显示", #selector(revealFile), true)
      menu.addItem(.separator())
      add("复制", #selector(copy(_:)), true, "c")
      add("创建副本", #selector(duplicate), canRename)
      add("插入到正文", #selector(insert), canRename)
      menu.addItem(.separator())
      add("重命名", #selector(renameAttachment), canRename)
    } else if entry?.nodePath != nil {
      add("编辑链接…", #selector(editMissingLink), session?.store.warning == nil)
    }
    if entry?.nodePath != nil { add("从正文移除", #selector(remove), session?.store.warning == nil) }
    else { add("移入回收站…", #selector(remove), canRename) }
    return menu
  }
  override func menu(for event: NSEvent) -> NSMenu? { attachmentMenu() }
  override func keyDown(with event: NSEvent) {
    if owner?.moveBetweenChromeControls(event, from: self) == true { return }
    guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
      super.keyDown(with: event)
      return
    }
    switch event.keyCode {
    case 125, 126, 115, 119:
      guard let rows = owner?.attachmentRows, let index = rows.firstIndex(of: self) else { return }
      let next = event.keyCode == 115 ? 0 : event.keyCode == 119 ? rows.count - 1
        : index + (event.keyCode == 125 ? 1 : -1)
      if rows.indices.contains(next), window?.makeFirstResponder(rows[next]) == true {
        rows[next].scrollToVisible(rows[next].bounds)
      }
    case 53: owner?.returnFromFormatToolbar()
    case 49: if entry?.exists == true { preview() }
    case 36, 76: if entry?.exists == true { openFile() }
    case 51, 117: if !event.isARepeat { remove() }
    default: super.keyDown(with: event)
    }
  }
  override func mouseDown(with event: NSEvent) {
    guard let window else { return }
    while let next = window.nextLeftDragEvent() {
      if next.type == .leftMouseUp {
        if bounds.contains(convert(next.locationInWindow, from: nil)) { performClick(nil) }
        return
      }
      if hypot(next.locationInWindow.x - event.locationInWindow.x,
        next.locationInWindow.y - event.locationInWindow.y) < 4 { continue }
      guard let entry, entry.exists, let owner, let session, owner.current === session,
        let url = try? owner.existingAttachment(entry.path, session: session) else { return }
      let payload = SidebarAttachmentDrag(tabID: session.tabID, path: entry.path)
      let board = NSPasteboardItem()
      board.setDraggedAttachment(url, image: !entry.directory && AttachmentNames.isImageFilename(entry.path))
      if let data = try? JSONEncoder().encode(payload) { board.setData(data, forType: SidebarAttachmentDrag.type) }
      let item = NSDraggingItem(pasteboardWriter: board)
      if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
        cacheDisplay(in: bounds, to: bitmap)
        let preview = NSImage(size: bounds.size)
        preview.addRepresentation(bitmap)
        item.setDraggingFrame(bounds, contents: preview)
      }
      beginDraggingSession(with: [item], event: next, source: self)
      return
    }
  }
  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

final class AttachmentNameEditor: NSObject, NSTextFieldDelegate {
  let field = NSTextField()
  weak var label: NSView?
  let wasHidden: Bool
  let previousAlpha: CGFloat
  private let removeDraft: (() -> Void)?
  let commit: (String) -> Void
  let cancel: () -> Void
  var submitting = false
  private var rowHeight: NSLayoutConstraint?
  init(
    label: NSView, name: String, leadingInset: CGFloat = 0, selectWholeName: Bool = false,
    removeDraft: (() -> Void)? = nil,
    commit: @escaping (String) -> Void, cancel: @escaping () -> Void
  ) {
    self.wasHidden = label.isHidden
    self.removeDraft = removeDraft
    self.previousAlpha = label.alphaValue
    self.label = label
    self.commit = commit
    self.cancel = cancel
    super.init()
    field.stringValue = name
    field.delegate = self
    field.font = .systemFont(ofSize: 14)
    field.usesSingleLineMode = true
    (field.cell as? NSTextFieldCell)?.isScrollable = true
    field.lineBreakMode = .byClipping
    if label is AttachmentSidebarButton {
      rowHeight = label.heightAnchor.constraint(greaterThanOrEqualToConstant: 26)
      rowHeight?.isActive = true
      label.superview?.layoutSubtreeIfNeeded()
    }
    field.frame = label.frame
    field.frame.origin.y = label.frame.midY - 12
    field.frame.size.height = 24
    if let parent = label.superview {
      field.frame.size.width = max(
        field.frame.width, min(220, parent.bounds.width - field.frame.minX))
    }
    if removeDraft != nil {
      field.focusRingType = .none
      field.wantsLayer = true
      field.layer?.cornerRadius = 5
      field.layer?.borderWidth = 1.5
      field.layer?.borderColor = NativeTheme.color("accent").cgColor
      field.autoresizingMask = [.width]
    } else { field.focusRingType = .exterior }
    field.isEditable = true
    field.isSelectable = true
    if leadingInset > 0 {
      let inset = min(leadingInset, max(0, field.frame.width - 48))
      field.frame.origin.x += inset
      field.frame.size.width -= inset
    } else { label.alphaValue = 0 }
    label.superview?.addSubview(field)
    field.window?.makeFirstResponder(field)
    (field.currentEditor() as? NSTextView)?.setSelectedRange(
      NSRange(location: 0, length: (selectWholeName ? name : (name as NSString).deletingPathExtension).utf16.count))
  }
  func dismiss() {
    submitting = true
    field.removeFromSuperview()
    rowHeight?.isActive = false
    label?.isHidden = wasHidden
    label?.alphaValue = previousAlpha
    removeDraft?()
  }
  func submit() {
    guard !submitting else { return }
    submitting = true
    commit(field.stringValue)
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.cancelOperation(_:)) {
      cancel()
      return true
    }
    if selector == #selector(NSResponder.insertNewline(_:)) {
      submit()
      return true
    }
    return false
  }
  func controlTextDidEndEditing(_ notification: Notification) {
    guard !submitting else { return }
    if removeDraft != nil { cancel() } else { submit() }
  }
}

extension NativeApp {
  func beginAttachmentRename(_ path: String, session: Session, label: NSView) {
    guard current === session, session.store.warning == nil else { return }
    focused?.unmarkText()
    attachmentNameEditor?.dismiss()
    attachmentNameEditor = nil
    let oldURL = session.store.url
    attachmentNameEditor = AttachmentNameEditor(
      label: label, name: URL(fileURLWithPath: path).lastPathComponent,
      commit: { [weak self] name in
        guard let self else { return }
        guard let editor = self.attachmentNameEditor else { return }
        self.performAfterAutomaticSaves {
          guard self.attachmentNameEditor === editor else { return }
          do {
            guard self.current === session, session.store.url == oldURL else {
              throw BundleFailure("文档位置已改变，请重新选择附件。")
            }
            try self.renameAttachment(path, to: name, session: session)
            self.attachmentNameEditor?.dismiss()
            self.attachmentNameEditor = nil
          } catch {
            self.attachmentNameEditor?.submitting = false
            self.show(error)
            self.attachmentNameEditor?.field.selectText(nil)
          }
        }
      },
      cancel: { [weak self] in
        guard let self else { return }
        self.attachmentNameEditor?.dismiss()
        self.attachmentNameEditor = nil
        if self.attachmentSidebarRefreshPending { self.refreshAttachmentsFromDisk(session) }
      })
  }

  private func undoAttachmentRename(
    _ path: String, name: String, session: Session, document: JSONValue, caret: EditorSelection?, actionName: String
  ) {
    do {
      try renameAttachment(path, to: name, session: session, restoring: document, caret: caret, actionName: actionName)
    } catch {
      session.undo.retainFailedAction(name: actionName) { [weak self] in
        self?.undoAttachmentRename(
          path, name: name, session: session, document: document, caret: caret, actionName: actionName)
      }
      if let handler = attachmentRenameErrorHandler {
        handler(error)
      } else {
        DispatchQueue.main.async { [weak self] in self?.show(error) }
      }
    }
  }

  func renameAttachment(
    _ source: String, to name: String, session: Session,
    restoring document: JSONValue? = nil, caret: EditorSelection? = nil, actionName: String = "重命名附件"
  ) throws {
    guard sessions.contains(where: { $0 === session }), session.store.warning == nil else {
      throw BundleFailure("文档当前无法修改附件。")
    }
    try requireAutomaticSaveFinished(session)
    try withAutomaticSavingSuspended {
      if current === session { focused?.unmarkText() }
      if session.attachmentLocations.blocked.contains(source) {
        throw BundleFailure("附件位置不明确，请先核对附件链接。")
      }
      let destination = try AttachmentRename.destination(for: source, name: name)
      if destination == source { return }
      let fromURL = try BundleStore.safeURL(source, in: session.store.url)
      let toURL = try BundleStore.safeURL(destination, in: session.store.url)
      let staged = session.stagedTree
      guard staged.files[destination] == nil, !staged.directories.contains(destination),
        !FileManager.default.fileExists(atPath: toURL.path)
      else { throw BundleFailure("已存在同名项目：\(name)") }
      let onDisk = FileManager.default.fileExists(atPath: fromURL.path)
      let directory =
        staged.directories.contains(source)
        || (try? fromURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
      guard onDisk || staged.files[source] != nil || staged.directories.contains(source) else {
        throw BundleFailure("找不到附件，请重新选择。")
      }
      let before = session.document
      let beforeCaret = current === session ? selection() : session.editorSelection
      let next =
        try document
        ?? AttachmentReferences.rename(
          before, root: session.store.url, from: fromURL, to: toURL, directory: directory)
      // Persist pending edits first so a disk rename can commit exactly three
      // document files plus one filesystem move in a recoverable transaction.
      if onDisk {
        try session.store.save(before, assets: staged.files, directories: staged.directories)
        session.markAssetsCommitted(staged, document: before)
        let action = try AttachmentRename.prepare(
          from: source, to: destination, in: session.store.url)
        try session.store.save(next, renaming: action)
      }
      let group = session.undo.groupingLevel == 0
      if group { session.undo.beginUndoGrouping() }
      session.undo.registerUndo(withTarget: self) { target in
        target.undoAttachmentRename(
          destination, name: URL(fileURLWithPath: source).lastPathComponent,
          session: session, document: before, caret: beforeCaret, actionName: actionName)
      }
      session.undo.setActionName(actionName)
      if group { session.undo.endUndoGrouping() }
      session.remapStagedAssets(from: source, to: destination)
      session.document = next
      scheduleDraftCheckpoint(session)
      session.automaticSaveError = nil
      session.editorSelection = caret ?? beforeCaret
      if current === session {
        renderKeepingViewport(selection: caret ?? beforeCaret)
      } else {
        renderTabs()
        refreshTitle()
      }
    }
    if current === session {
      if saveActionInProgress {
        deferredAutomaticSaveSession = session
      } else {
        scheduleAutomaticSave(session)
      }
    }
  }
}
