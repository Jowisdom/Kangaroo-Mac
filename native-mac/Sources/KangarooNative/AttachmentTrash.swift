import AppKit
import KangarooCore

/// Keyboard confirmation must never turn a second Return into a deletion.
enum RecycleBinAction {
  case move(String, references: Int = 0)
  case cleanup(Int)
  case purge(String?)
  case empty

  func alert() -> NSAlert {
    let english = NativeLanguage.current == "en"
    let alert = NSAlert()
    alert.alertStyle = .warning
    let action: String
    switch self {
    case .move(let name, let references):
      alert.messageText = english ? "Move “\(name)” to the Recycle Bin?" : "将“\(name)”移入回收站？"
      let warning = references == 0 ? "" : english
        ? (references == 1 ? "1 reference may break. " : "\(references) references may break. ")
        : "正文中有 \(references) 处附件引用可能失效。"
      alert.informativeText = warning + (english
        ? "You can restore this item from the Recycle Bin in Kangaroo." : "可在 Kangaroo 的“回收站”中恢复。")
      action = "移入回收站"
    case .cleanup(let count):
      alert.messageText = english
        ? (count == 1 ? "Move 1 unreferenced attachment to the Recycle Bin?"
          : "Move \(count) unreferenced attachments to the Recycle Bin?")
        : "将 \(count) 个未引用附件移入回收站？"
      alert.informativeText = english
        ? "Only files and folders not linked from this document will move. You can restore them from the Recycle Bin in Kangaroo."
        : "只会移走当前文档未引用的文件和文件夹，可在 Kangaroo 的“回收站”中恢复。"
      action = "移入回收站"
    case .purge(let name):
      if let name {
        alert.messageText = english ? "Permanently delete “\(name)”?" : "永久删除“\(name)”？"
      } else { alert.messageText = NativeLanguage.text("确定要永久删除所选项目吗？") }
      alert.informativeText = NativeLanguage.text("此操作不可撤销。")
      action = "永久删除"
    case .empty:
      alert.messageText = NativeLanguage.text("确定要永久清空回收站吗？")
      alert.informativeText = NativeLanguage.text("此操作不可撤销。")
      action = "清空回收站"
    }
    alert.addButton(withTitle: NativeLanguage.text("取消")).keyEquivalent = "\r"
    let remove = alert.addButton(withTitle: NativeLanguage.text(action))
    remove.hasDestructiveAction = true
    remove.keyEquivalent = ""
    return alert
  }
}

extension NativeApp {
  func requestAttachmentDeletion(_ path: String, session: Session) {
    guard current === session, session.store.warning == nil else { return }
    focused?.unmarkText()
    performAfterAutomaticSaves { [weak self] in
      guard let self, self.current === session else { return }
      let confirmed: Bool
      if let handler = self.attachmentDeleteConfirmation {
        confirmed = handler(path)
      } else {
        let name = (path as NSString).lastPathComponent
        let affected = AttachmentReferences.count(
          in: session.document, root: session.store.url,
          source: session.store.url.appendingPathComponent(path))
        confirmed = RecycleBinAction.move(name, references: affected).alert().runModal() == .alertSecondButtonReturn
      }
      guard confirmed else { return }
      do { try self.deleteAttachmentFile(path, session: session) } catch {
        self.reportTrashError(error)
      }
    }
  }
  func reportTrashError(_ error: Error) {
    if let handler = attachmentTrashErrorHandler {
      handler(error)
    } else {
      DispatchQueue.main.async { [weak self] in self?.show(error) }
    }
  }
  @discardableResult func deleteAttachmentFile(_ path: String, session: Session) throws
    -> TrashItem?
  {
    guard sessions.contains(where: { $0 === session }), session.store.warning == nil else {
      throw BundleFailure("文档当前无法修改附件。")
    }
    try requireAutomaticSaveFinished(session)
    // A draft has no durable parent for a recycle bin. First save publishes its
    // pending files; canceling that panel leaves the draft and history intact.
    guard try saveSession(session) else { return nil }
    let item = try moveAttachmentToTrash(path, session: session)
    cleanupKnownTrashRoots()
    refreshAfterTrashMutation()
    return item
  }
  func trashUnreferencedAttachments(_ paths: [String], session: Session,
    expected: [String: MediaFileState]? = nil) throws {
    guard current === session, session.store.warning == nil else { return }
    // Names may have changed while the confirmation sheet was open.
    refreshAttachmentsFromDisk(session)
    try session.attachmentLocations.checkCleanup(session)
    guard try saveSession(session) else { return }
    let currentOrphans = Set(AttachmentSidebarContents(session).unreferenced.map(\.path))
    let group = session.undo.groupingLevel == 0
    if group { session.undo.beginUndoGrouping() }
    defer {
      if group { session.undo.endUndoGrouping() }
      cleanupKnownTrashRoots()
      refreshAfterTrashMutation()
    }
    for path in paths where currentOrphans.contains(path) {
      if let expected {
        guard let previous = expected[path],
          let url = try? BundleStore.safeURL(path, in: session.store.url),
          MediaFileState(url) == previous else { continue }
      }
      _ = try moveAttachmentToTrash(path, session: session)
    }
  }
  private func moveAttachmentToTrash(_ path: String, session: Session) throws -> TrashItem {
    let trash = TrashStore(root: TrashStore.root(for: session.store.url, workspace: workspace))
    let item = try trash.trashAttachment(path, bundle: session.store)
    registerTrashUndo(session, name: "删除附件") { [weak self] in
      self?.undoAttachmentDeletion(item, trash: trash, session: session)
    }
    return item
  }
  private func registerTrashUndo(_ session: Session, name: String, action: @escaping () -> Void) {
    let group = session.undo.groupingLevel == 0
    if group { session.undo.beginUndoGrouping() }
    session.undo.registerUndo(withTarget: self) { _ in action() }
    session.undo.setActionName(name)
    if group { session.undo.endUndoGrouping() }
  }
  private func undoAttachmentDeletion(_ item: TrashItem, trash: TrashStore, session: Session) {
    // A separately restored, permanently deleted or expired item is no longer
    // undoable. Consume that historical step, as the old app does, so it cannot
    // trap every earlier text edit behind an impossible filesystem retry.
    let fm = FileManager.default
    if fm.fileExists(atPath: trash.root.path), !fm.fileExists(atPath: item.metadataPath),
      !fm.fileExists(atPath: item.metadata["payloadPath"].string)
    {
      refreshAfterTrashMutation()
      return
    }
    do {
      let restored = try trash.restore(item)
      let bundle = session.store.url.standardizedFileURL.resolvingSymlinksInPath()
      registerTrashUndo(session, name: "删除附件") { [weak self] in
        self?.redoAttachmentDeletion(restored, expectedBundle: bundle, session: session)
      }
      refreshAfterTrashMutation()
    } catch {
      session.undo.retainFailedAction(name: "删除附件") { [weak self] in
        self?.undoAttachmentDeletion(item, trash: trash, session: session)
      }
      reportTrashError(error)
    }
  }
  private func redoAttachmentDeletion(_ url: URL, expectedBundle: URL, session: Session) {
    do {
      guard session.store.url.resolvingSymlinksInPath() == expectedBundle,
        url.path.hasPrefix(expectedBundle.path + "/attachments/")
      else {
        throw BundleFailure("文档位置已改变，无法重做附件删除。")
      }
      _ = try deleteAttachmentFile(
        String(url.path.dropFirst(expectedBundle.path.count + 1)), session: session)
    } catch {
      session.undo.retainFailedAction(name: "删除附件") { [weak self] in
        self?.redoAttachmentDeletion(url, expectedBundle: expectedBundle, session: session)
      }
      reportTrashError(error)
    }
  }
  func refreshAfterTrashMutation() {
    renderKeepingViewport(selection: selection())
    if workspace != nil { reloadWorkspaceTree() }
    trashPanel?.reload()
  }
  @objc func showTrash() {
    let root: URL?
    if let session = current, !session.isUntitled {
      root = TrashStore.root(for: session.store.url, workspace: workspace)
    } else {
      root = workspace
    }
    guard let root else { return }
    presentTrash(root)
  }
  @objc func showWorkspaceTrash() { if let workspace { presentTrash(workspace) } }
  func presentTrash(_ root: URL) {
    trashPanel?.close()
    let panel = NativeTrashPanel(store: TrashStore(root: root), retention: configuredTrashRetention)
    panel.didChangeRetention = { [weak self] days in self?.saveTrashRetention(days) }
    panel.didRestore = { [weak self] in self?.refreshAfterTrashMutation() }
    trashPanel = panel
    panel.showWindow(nil)
    panel.window?.makeKeyAndOrderFront(nil)
  }
}

final class NativeTrashPanel: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
  let store: TrashStore
  let table = NSTableView()
  let message = NSTextField(labelWithString: "")
  let restoreButton = NSButton(title: NativeLanguage.text("恢复所选项目"), target: nil, action: #selector(restoreSelected))
  let deleteButton = NSButton(title: NativeLanguage.text("永久删除…"), target: nil, action: #selector(deleteSelected))
  let emptyButton = NSButton(title: NativeLanguage.text("清空回收站…"), target: nil, action: #selector(emptyTrash))
  let retentionPicker = NSPopUpButton()
  private let retentionLabel = NSTextField(labelWithString: "")
  private let refresh = NSButton()
  private let apply = NSButton()
  private var reloadError: String?
  let retentionStatus = NSTextField(labelWithString: "")
  var confirmation: ((String) -> Bool)?
  var errorHandler: ((Error) -> Void)?
  var didChangeRetention: ((Int) -> Void)?
  private(set) var configuredRetention: Int?
  var items: [TrashItem] = []
  var didRestore: (() -> Void)?
  init(store: TrashStore, retention: Int? = nil) {
    self.store = store
    self.configuredRetention = retention
    let window = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 820, height: 460),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.minSize = NSSize(width: 760, height: 320)
    window.isReleasedWhenClosed = false
    super.init(window: window)
    let content = window.contentView!
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    scroll.documentView = table
    table.dataSource = self
    table.delegate = self
    table.rowHeight = 28
    table.allowsMultipleSelection = true
    table.usesAlternatingRowBackgroundColors = true
    for (key, width) in [("name", 220.0), ("date", 170.0), ("path", 280.0)] {
      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key))
      column.width = width
      table.addTableColumn(column)
    }
    table.target = self
    table.doubleAction = #selector(restoreSelected)
    restoreButton.target = self
    restoreButton.bezelStyle = .rounded
    refresh.target = self
    refresh.action = #selector(refreshItems)
    refresh.bezelStyle = .rounded
    deleteButton.target = self
    emptyButton.target = self
    deleteButton.bezelStyle = .rounded
    emptyButton.bezelStyle = .rounded
    for day in TrashStore.retentionChoices {
      retentionPicker.addItem(withTitle: String(day))
      retentionPicker.lastItem?.tag = day
    }
    retentionPicker.selectItem(withTag: retention ?? 0)
    retentionPicker.target = self
    retentionPicker.action = #selector(updateStatus)
    apply.target = self
    apply.action = #selector(applyRetention)
    apply.bezelStyle = .rounded
    retentionStatus.font = .systemFont(ofSize: 12)
    deleteButton.contentTintColor = .systemRed
    emptyButton.contentTintColor = .systemRed
    restoreButton.controlSize = .regular
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    retentionStatus.textColor = .secondaryLabelColor
    retentionStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    for view in [
      scroll, message, restoreButton, refresh, deleteButton, emptyButton, retentionLabel,
      retentionPicker, apply, retentionStatus,
    ] {
      view.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(view)
    }
    message.lineBreakMode = .byTruncatingMiddle
    message.textColor = .secondaryLabelColor
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
      scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
      scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
      scroll.bottomAnchor.constraint(equalTo: retentionPicker.topAnchor, constant: -12),
      restoreButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
      restoreButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
      refresh.trailingAnchor.constraint(equalTo: restoreButton.leadingAnchor, constant: -10),
      refresh.centerYAnchor.constraint(equalTo: restoreButton.centerYAnchor),
      message.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
      message.centerYAnchor.constraint(equalTo: retentionPicker.centerYAnchor),
      message.trailingAnchor.constraint(
        lessThanOrEqualTo: retentionLabel.leadingAnchor, constant: -10),
      retentionPicker.bottomAnchor.constraint(equalTo: restoreButton.topAnchor, constant: -12),
      apply.trailingAnchor.constraint(equalTo: restoreButton.trailingAnchor),
      apply.centerYAnchor.constraint(equalTo: retentionPicker.centerYAnchor),
      retentionPicker.trailingAnchor.constraint(equalTo: apply.leadingAnchor, constant: -10),
      retentionPicker.widthAnchor.constraint(equalToConstant: 145),
      retentionLabel.trailingAnchor.constraint(
        equalTo: retentionPicker.leadingAnchor, constant: -10),
      retentionLabel.centerYAnchor.constraint(equalTo: retentionPicker.centerYAnchor),
      deleteButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
      deleteButton.centerYAnchor.constraint(equalTo: restoreButton.centerYAnchor),
      emptyButton.leadingAnchor.constraint(equalTo: deleteButton.trailingAnchor, constant: 10),
      emptyButton.centerYAnchor.constraint(equalTo: restoreButton.centerYAnchor),
      retentionStatus.leadingAnchor.constraint(equalTo: emptyButton.trailingAnchor, constant: 12),
      retentionStatus.trailingAnchor.constraint(
        lessThanOrEqualTo: refresh.leadingAnchor, constant: -8),
      retentionStatus.centerYAnchor.constraint(equalTo: restoreButton.centerYAnchor),
    ])
    updateLanguage()
    window.center()
    reload()
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  func updateLanguage() {
    let text = NativeLanguage.text
    window?.title = text("回收站") + " — " + store.root.lastPathComponent
    for (key, label) in [("name", "名称"), ("date", "删除时间"), ("path", "原位置")] {
      table.tableColumn(withIdentifier: .init(key))?.title = text(label)
    }
    restoreButton.title = text("恢复所选项目")
    deleteButton.title = text("永久删除…")
    emptyButton.title = text("清空回收站…")
    refresh.title = text("刷新")
    retentionLabel.stringValue = text("自动清理时间")
    retentionPicker.setAccessibilityLabel(retentionLabel.stringValue)
    apply.title = text("保存设置")
    for option in retentionPicker.itemArray {
      option.title = option.tag == 0 ? text("永不自动清理")
        : (NativeLanguage.current == "en" ? "\(option.tag) days" : "\(option.tag) 天")
    }
    retentionPicker.synchronizeTitleAndSelectedItem()
    updateStatus()
  }
  @objc private func updateStatus() {
    let count = items.count
    message.stringValue = reloadError ?? (NativeLanguage.current == "en"
      ? (count == 1 ? "1 item" : "\(count) items") : "\(count) 个项目")
    let pending = retentionPicker.selectedTag() != (configuredRetention ?? 0)
    retentionStatus.stringValue = pending ? NativeLanguage.text("保存设置后生效") : ""
    apply.isEnabled = pending
  }
  @objc func refreshItems() { reload() }
  func reload() {
    // Reordering or removing a row must not select its replacement for deletion.
    let selected = Set(table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0].metadataPath : nil })
    do {
      if let configuredRetention { try store.cleanup(retentionDays: configuredRetention) }
      items = try store.items()
      reloadError = nil
    } catch {
      items = []
      reloadError = error.localizedDescription
    }
    updateStatus()
    table.reloadData()
    let indexes = IndexSet(items.indices.filter { selected.contains(items[$0].metadataPath) })
    table.selectRowIndexes(indexes, byExtendingSelection: false)
    restoreButton.isEnabled = !indexes.isEmpty
    deleteButton.isEnabled = !indexes.isEmpty
  }
  func numberOfRows(in tableView: NSTableView) -> Int { items.count }
  func tableViewSelectionDidChange(_ notification: Notification) {
    restoreButton.isEnabled = !table.selectedRowIndexes.isEmpty
    deleteButton.isEnabled = restoreButton.isEnabled
  }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    let item = items[row]
    let text: String
    switch tableColumn?.identifier.rawValue {
    case "name": text = item.name
    case "date":
      if let date = item.deletionDate {
        text = DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .short)
      } else {
        text = NativeLanguage.current == "en" ? "Unknown · kept" : "时间未知 · 不自动清理"
      }
    default: text = item.originalPath
    }
    let label = NSTextField(labelWithString: text)
    label.lineBreakMode = .byTruncatingMiddle
    label.toolTip = text
    return label
  }
  private func confirm(_ action: RecycleBinAction) -> Bool {
    let alert = action.alert()
    if let confirmation { return confirmation(alert.messageText) }
    return alert.runModal() == .alertSecondButtonReturn
  }
  private func report(_ error: Error) {
    if let errorHandler {
      errorHandler(error)
      return
    }
    guard let window else { return }
    NSAlert(error: error).beginSheetModal(for: window)
  }
  @objc func deleteSelected() {
    let selected = table.selectedRowIndexes.compactMap {
      items.indices.contains($0) ? items[$0] : nil
    }
    guard !selected.isEmpty, confirm(.purge(selected.count == 1 ? selected[0].name : nil)) else { return }
    do { try store.permanentlyDelete(selected) } catch { report(error) }
    reload()
    didRestore?()
  }
  @objc func emptyTrash() {
    guard confirm(.empty) else { return }
    do { try store.empty() } catch { report(error) }
    reload()
    didRestore?()
  }
  @objc func applyRetention() {
    guard let days = retentionPicker.selectedItem?.tag,
      TrashRetention.confirm(days, replacing: configuredRetention, using: confirmation) else {
      retentionPicker.selectItem(withTag: configuredRetention ?? 0)
      updateStatus()
      return
    }
    if let didChangeRetention { didChangeRetention(days) } else { updateRetention(days) }
  }
  func updateRetention(_ days: Int) {
    configuredRetention = days
    retentionPicker.selectItem(withTag: days)
    if window?.isVisible == true { reload() }
  }
  @objc func restoreSelected() {
    let selected = table.selectedRowIndexes.compactMap {
      items.indices.contains($0) ? items[$0] : nil
    }
    var errors: [String] = []
    for item in selected {
      do { try store.restore(item) } catch {
        errors.append(item.name + "：" + error.localizedDescription)
      }
    }
    reload()
    didRestore?()
    if !errors.isEmpty, let window {
      let alert = NSAlert()
      alert.messageText = NativeLanguage.text("部分项目未能恢复")
      alert.informativeText = errors.joined(separator: "\n")
      alert.beginSheetModal(for: window)
    }
  }
}
