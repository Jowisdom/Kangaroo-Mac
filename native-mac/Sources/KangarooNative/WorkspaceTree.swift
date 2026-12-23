import AppKit
import KangarooCore

extension NativeApp {
  static let workspacePreference = "native.workspace.root.v1"
  static let workspaceOrderPreference = "native.workspace.order.v1"

  private var savedWorkspaceRoot: URL? {
    guard let path = sidebarLayoutDefaults?.string(forKey: Self.workspacePreference),
      path.hasPrefix("/"), !path.contains("\0") else { return nil }
    return URL(fileURLWithPath: path, isDirectory: true)
  }

  var canCloseWorkspace: Bool { workspace != nil || savedWorkspaceRoot != nil }

  func setWorkspaceRoot(_ location: URL?, restoring: Bool = false) {
    if let location {
      do { try requireOutsideDrafts(location) } catch {
        if !restoring { show(error) }
        return
      }
    }
    searchSidebar.workspaceChanged()
    calendarWorkspace?.close()
    calendarUndo = nil
    lastCalendarViewport = nil
    workspaceWatch?.stop()
    workspaceWatch = nil
    endWorkspaceInlineRename()
    let candidate = location?.standardizedFileURL.resolvingSymlinksInPath()
    workspace = candidate.flatMap { WorkspaceFiles.entry($0)?.kind == .directory ? $0 : nil }
    if reminderTimer != nil { workspaceTodos.use(workspace); scheduleReminderScan() }
    expandedWorkspaceFolders.removeAll()
    selectedWorkspaceEntry = nil
    workspaceOrder = WorkspaceFolderOrder()
    if let workspace {
      if let raw = sidebarLayoutDefaults?.data(forKey: Self.workspaceOrderPreference + workspace.path),
        let order = try? JSONDecoder().decode(WorkspaceFolderOrder.self, from: raw) { workspaceOrder = order }
      for name in [WorkspaceFiles.diary, WorkspaceFiles.trash] {
        if let directory = try? BundleStore.safeURL(name, in: workspace),
          !FileManager.default.fileExists(atPath: directory.path) {
          try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
      }
      if !NativeRuntime.checking {
        workspaceWatch = WorkspaceWatch(root: workspace) { [weak self] in
          guard let self, self.workspace?.path == workspace.path else { return }
          if self.workspaceInlineRename == nil { self.reloadWorkspaceTree() }
        }
      }
    }
    // An unmounted volume must not turn a launch-time restore into a user-requested close.
    if !restoring {
      sidebarLayoutDefaults?.set(workspace?.path, forKey: Self.workspacePreference)
    }
    hideSearch()
    refreshDocumentTodos()
    reloadWorkspaceTree()
    if current == nil { render() }
    cleanupKnownTrashRoots()
  }

  @objc func restoreWorkspaceRoot() {
    if let savedWorkspaceRoot { setWorkspaceRoot(savedWorkspaceRoot, restoring: true) }
  }

  @objc func closeWorkspace() { setWorkspaceRoot(nil) }
  @objc func refreshWorkspace() { reloadWorkspaceTree() }
  @objc func collapseWorkspace() {
    expandedWorkspaceFolders.removeAll()
    reloadWorkspaceTree()
  }

  func isWorkspaceTrash(_ url: URL) -> Bool {
    workspace.map { WorkspaceFiles.contains(url, in: $0.appendingPathComponent(WorkspaceFiles.trash)) } ?? false
  }
  func isWorkspaceDiary(_ url: URL) -> Bool {
    workspace.map { WorkspaceFiles.contains(url, in: $0.appendingPathComponent(WorkspaceFiles.diary)) } ?? false
  }
  func workspaceEntries(in folder: URL) -> [WorkspaceEntry] {
    guard let workspace else { return [] }
    var entries = WorkspaceFiles.entries(in: folder, root: workspace, order: workspaceOrder)
    if let root = draftRecoveryRoot, folder.standardizedFileURL.path == root.deletingLastPathComponent().standardizedFileURL.path {
      entries.removeAll { $0.url.standardizedFileURL.path == root.standardizedFileURL.path }
    }
    if folder.path == workspace.appendingPathComponent(WorkspaceFiles.trash).path,
      let items = try? TrashStore(root: workspace).items() {
      let existing = Set(entries.map { $0.url.resolvingSymlinksInPath().path })
      for item in items {
        let path = item.metadata["payloadPath"].string
        guard !path.isEmpty else { continue }
        let payload = URL(fileURLWithPath: path)
        if let entry = WorkspaceFiles.entry(payload), !existing.contains(payload.resolvingSymlinksInPath().path) {
          entries.append(entry)
        }
      }
    }
    return entries
  }

  func reloadWorkspaceTree(reveal: URL? = nil) {
    guard workspaceInlineRename == nil else { return }
    let clip = workspaceScroll?.contentView
    let originalOffset = clip?.bounds.origin ?? .zero
    let wasFocusedOnRow = window.firstResponder as? WorkspaceTreeButton
    let focusedURL = wasFocusedOnRow?.entry?.url
    clear(tree)
    if let workspace {
      workspaceHeading.stringValue = workspace.lastPathComponent.isEmpty ? workspace.path : workspace.lastPathComponent
      workspaceHeading.toolTip = workspace.path
      populateWorkspace(workspace, depth: 0)
    } else if let savedWorkspaceRoot {
      showUnavailableWorkspace(savedWorkspaceRoot)
    } else {
      workspaceHeading.stringValue = NativeLanguage.text("工作空间")
      workspaceHeading.toolTip = nil
    }
    if tree.arrangedSubviews.isEmpty {
      tree.addArrangedSubview(sidebarEmptyLabel(workspace == nil ? "尚未选择工作空间" : "空工作空间"))
    }
    workspaceHeaderButtons.forEach { $0.isHidden = workspace == nil }
    workspaceOpenButton?.isHidden = workspace != nil
    let hint = NativeLanguage.current == "en" ? "Press Down Arrow to browse the workspace." : "按下方向键浏览工作空间。"
    let hasRows = tree.arrangedSubviews.contains { $0 is WorkspaceRowButton }
    for control in workspaceHeaderButtons + [workspaceOpenButton].compactMap({ $0 }) {
      control.setAccessibilityHelp(hasRows ? hint : nil)
    }
    workspaceHeaderView?.needsLayout = true
    refreshWorkspaceSelection()
    if let scroll = workspaceScroll, let clip {
      window.contentView?.layoutSubtreeIfNeeded()
      clip.scroll(to: originalOffset)
      scroll.reflectScrolledClipView(clip)
    }
    if let reveal, let row = workspaceRow(reveal) { row.scrollToVisible(row.bounds) }
    if let focusedURL {
      let next: NSView? = (workspaceRow(reveal ?? focusedURL) as NSView?) ?? workspaceScroll
      window.makeFirstResponder(next)
    }
    if !rebuilding { paintTheme() }
  }

  private func showUnavailableWorkspace(_ folder: URL) {
    workspaceHeading.stringValue = folder.lastPathComponent.isEmpty ? folder.path : folder.lastPathComponent
    workspaceHeading.toolTip = folder.path
    let english = NativeLanguage.current == "en"
    let message = NSTextField(wrappingLabelWithString: english
      ? "Workspace unavailable. Check the drive and folder permissions. Kangaroo will try again on launch."
      : "暂时无法访问工作空间。请检查磁盘连接和文件夹权限。下次启动时会自动重试。")
    message.identifier = .init("theme-muted")
    message.font = typography.ui(12)
    message.toolTip = folder.path
    message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    tree.addArrangedSubview(message)
    message.widthAnchor.constraint(equalTo: tree.widthAnchor,
      constant: -tree.edgeInsets.left - tree.edgeInsets.right).isActive = true
    let retry = WorkspaceRowButton(title: english ? "Try Again" : "重试", target: self,
      action: #selector(restoreWorkspaceRoot))
    retry.toolTip = folder.path
    addSidebarRow(retry, symbol: "arrow.clockwise", in: tree)
  }

  private func populateWorkspace(_ folder: URL, depth: Int) {
    for entry in workspaceEntries(in: folder) {
      let reserved = entry.kind == .directory && depth == 0
      let trashRoot = reserved && entry.url.lastPathComponent == WorkspaceFiles.trash
      let diaryRoot = reserved && entry.url.lastPathComponent == WorkspaceFiles.diary
      let title = trashRoot ? NativeLanguage.text("回收站") : diaryRoot ? NativeLanguage.text("日记") : entry.name
      let row = WorkspaceTreeButton(title: title, target: self, action: #selector(selectWorkspaceRow(_:)))
      row.configure(entry, owner: self)
      let expanded = expandedWorkspaceFolders.contains(entry.url.path)
      row.isExpanded = expanded
      let symbol = trashRoot ? "trash" : diaryRoot ? "calendar"
        : entry.kind == .directory ? "folder" : "doc"
      addSidebarRow(row, symbol: symbol, depth: depth, in: tree)
      row.rowIndent += 15
      row.setAccessibilityValue(entry.kind == .directory ? NativeLanguage.text(expanded ? "已展开" : "已折叠") : nil)
      if entry.kind == .directory && expanded { populateWorkspace(entry.url, depth: depth + 1) }
    }
  }

  func workspaceRow(_ url: URL) -> WorkspaceTreeButton? {
    tree.arrangedSubviews.first { $0.identifier?.rawValue == url.path } as? WorkspaceTreeButton
  }

  func refreshWorkspaceSelection() {
    for row in tree.arrangedSubviews.compactMap({ $0 as? WorkspaceTreeButton }) {
      let selected = selectedWorkspaceEntry?.path == row.identifier?.rawValue
      guard selected != (row.state == .on) else { continue }
      row.state = selected ? .on : .off
      row.needsDisplay = true
    }
  }

  @objc func selectWorkspaceRow(_ row: WorkspaceTreeButton) {
    guard let entry = row.entry else { return }
    selectedWorkspaceEntry = entry.url
    refreshWorkspaceSelection()
    switch entry.kind {
    case .directory:
      if expandedWorkspaceFolders.remove(entry.url.path) == nil { expandedWorkspaceFolders.insert(entry.url.path) }
      reloadWorkspaceTree(reveal: entry.url)
      if let button = workspaceRow(entry.url) { window.makeFirstResponder(button) }
    case .bundle:
      openWorkspaceDocument(entry.url)
    case .file:
      NSWorkspace.shared.open(entry.url)
    }
  }

  func openWorkspaceDocument(_ url: URL) {
    open(url)
    if let store = current?.store, store.manifest["textbundleImport"]["sourcePath"].string == url.path {
      reloadWorkspaceTree(reveal: store.url)
    }
  }

  func expandWorkspaceAncestors(of url: URL) {
    guard let workspace else { return }
    var parent = url.deletingLastPathComponent()
    while parent.path != workspace.path && WorkspaceFiles.contains(parent, in: workspace) {
      expandedWorkspaceFolders.insert(parent.path)
      parent.deleteLastPathComponent()
    }
  }

  func revealWorkspaceEntry(_ url: URL) {
    expandWorkspaceAncestors(of: url)
    selectedWorkspaceEntry = url
    reloadWorkspaceTree(reveal: url)
  }

  func syncWorkspaceEntry(to session: Session?) {
    guard let workspace else { return }
    let url = session.flatMap { $0.isUntitled ? nil : $0.store.url }
    if let url, let row = workspaceRow(url) {
      selectedWorkspaceEntry = url
      refreshWorkspaceSelection()
      row.scrollToVisible(row.bounds)
    } else if let url, WorkspaceFiles.contains(url, in: workspace) {
      revealWorkspaceEntry(url)
    } else {
      selectedWorkspaceEntry = nil
      refreshWorkspaceSelection()
    }
  }

  func saveWorkspaceOrder() {
    guard let workspace, let defaults = sidebarLayoutDefaults,
      let data = try? JSONEncoder().encode(workspaceOrder) else { return }
    defaults.set(data, forKey: Self.workspaceOrderPreference + workspace.path)
  }
  func setWorkspaceSort(_ mode: WorkspaceSortMode, for folder: URL) {
    workspaceOrder.modes[folder.path] = mode
    if mode == .manual {
      workspaceOrder.entries[folder.path] = workspaceEntries(in: folder)
        .filter { !isWorkspaceTrash($0.url) }.map { $0.url.path }
    }
    saveWorkspaceOrder()
    reloadWorkspaceTree()
  }
  func reorderWorkspaceEntry(_ source: URL, relativeTo target: URL, after: Bool) -> Bool {
    let parent = target.deletingLastPathComponent()
    guard parent.path == source.deletingLastPathComponent().path, workspaceOrder.mode(parent) == .manual,
      !isWorkspaceTrash(source), !isWorkspaceTrash(target), !isWorkspaceDiary(source), !isWorkspaceDiary(target),
      source.path != target.path else { return false }
    var entries = workspaceEntries(in: parent).filter { !isWorkspaceTrash($0.url) }.map { $0.url.path }
    guard entries.contains(source.path) else { return false }
    entries.removeAll { $0 == source.path }
    guard let index = entries.firstIndex(of: target.path) else { return false }
    entries.insert(source.path, at: index + (after ? 1 : 0))
    workspaceOrder.entries[parent.path] = entries
    saveWorkspaceOrder()
    revealWorkspaceEntry(source)
    return true
  }
  func recordWorkspaceArrival(_ target: URL, anchor: URL? = nil, after: Bool = true) {
    let parent = target.deletingLastPathComponent()
    guard workspaceOrder.mode(parent) == .manual else { return }
    var entries = workspaceEntries(in: parent).filter { $0.url.path != target.path && !isWorkspaceTrash($0.url) }.map { $0.url.path }
    let index = anchor.flatMap { entries.firstIndex(of: $0.path) }
    entries.insert(target.path, at: index.map { $0 + (after ? 1 : 0) } ?? entries.count)
    workspaceOrder.entries[parent.path] = entries
    saveWorkspaceOrder()
  }
  func remapWorkspacePaths(_ source: URL, to target: URL?) {
    workspaceOrder.remap(source, to: target)
    saveWorkspaceOrder()
    expandedWorkspaceFolders = Set(expandedWorkspaceFolders.compactMap { path in
      guard path == source.path || path.hasPrefix(source.path + "/") else { return path }
      return target.map { $0.path + path.dropFirst(source.path.count) }
    })
    if let selectedWorkspaceEntry, WorkspaceFiles.contains(selectedWorkspaceEntry, in: source) {
      self.selectedWorkspaceEntry = target
    }
  }

  func workspaceContextMenu(for entry: WorkspaceEntry) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let url = entry.url
    let isRoot = workspace?.path == url.path
    let inTrash = isWorkspaceTrash(url)
    let trashRoot = workspace?.appendingPathComponent(WorkspaceFiles.trash).path == url.path
    let diaryRoot = workspace?.appendingPathComponent(WorkspaceFiles.diary).path == url.path
    func add(_ title: String, _ command: String, to menu: NSMenu) -> NSMenuItem {
      let item = menu.addItem(withTitle: NativeLanguage.text(title), action: #selector(workspaceMenuAction(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = url
      item.identifier = .init(command)
      return item
    }
    if entry.kind == .bundle { _ = add("打开文档", "open", to: menu) }
    if !inTrash && !isWorkspaceDiary(url) {
      _ = add("新建文档", "new-document", to: menu)
      _ = add("新建文件夹", "new-folder", to: menu)
    }
    if entry.kind == .directory && !inTrash {
      let sort = add("排序方式", "sort", to: menu)
      sort.submenu = NSMenu()
      sort.submenu?.autoenablesItems = false
      for mode in WorkspaceSortMode.allCases {
        let item = add(mode.title, "sort:" + mode.rawValue, to: sort.submenu!)
        item.state = workspaceOrder.mode(url) == mode ? .on : .off
      }
    }
    if !isRoot && !inTrash && !isWorkspaceDiary(url) {
      _ = add("重命名", "rename", to: menu)
      _ = add(entry.kind == .bundle ? "复制文档" : "复制文件夹", "duplicate", to: menu)
    }
    _ = add("打开所在目录", "reveal", to: menu)
    if trashRoot {
      _ = add("清空回收站", "empty-trash", to: menu)
    } else if inTrash {
      _ = add("还原", "restore-trash", to: menu)
      _ = add("永久删除", "purge-trash", to: menu)
    } else if !diaryRoot {
      _ = add(entry.kind == .bundle ? "删除文档" : "删除文件夹", "trash", to: menu)
    }
    return menu
  }

  @objc func workspaceMenuAction(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL, let command = sender.identifier?.rawValue else { return }
    if command.hasPrefix("sort:"), let mode = WorkspaceSortMode(rawValue: String(command.dropFirst(5))) {
      setWorkspaceSort(mode, for: url)
      return
    }
    switch command {
    case "open": openWorkspaceDocument(url)
    case "new-document", "new-folder":
      let directory = WorkspaceFiles.entry(url)?.kind == .directory ? url : url.deletingLastPathComponent()
      createWorkspaceDefault(command == "new-document" ? .document : .folder, in: directory)
    case "rename": beginWorkspaceInlineRename(url)
    case "reveal": NSWorkspace.shared.activateFileViewerSelecting([url])
    case "duplicate":
      do { try copyWorkspaceEntry(url, into: url.deletingLastPathComponent(), anchor: url) }
      catch { show(error) }
    case "trash":
      guard RecycleBinAction.move(url.lastPathComponent).alert().runModal() == .alertSecondButtonReturn else { return }
      performAfterAutomaticSaves {
        do { _ = try self.trashWorkspaceEntry(url) } catch { self.show(error) }
      }
    case "restore-trash", "purge-trash", "empty-trash":
      handleWorkspaceTrashAction(command, url: url)
    default: break
    }
  }

  private func handleWorkspaceTrashAction(_ command: String, url: URL) {
    guard let workspace else { return }
    let store = TrashStore(root: workspace)
    do {
      if command == "restore-trash" {
        guard let record = workspaceTrashItem(at: url) else { throw BundleFailure(NativeLanguage.text("找不到回收站元数据，无法还原。")) }
        _ = try store.restore(record)
      } else {
        let empty = command == "empty-trash"
        let prompt: RecycleBinAction = empty ? .empty : .purge(url.lastPathComponent)
        guard prompt.alert().runModal() == .alertSecondButtonReturn else { return }
        if empty { try store.empty() }
        else if let item = workspaceTrashItem(at: url) { try store.permanentlyDelete([item]) }
        else { try store.permanentlyDeleteUntracked(url) }
      }
      refreshAfterTrashMutation()
    } catch { show(error) }
  }

  @objc func newWorkspaceDocument() { if let directory = workspaceCreationTarget() { createWorkspaceDefault(.document, in: directory) } }
  @objc func newWorkspaceFolder() { if let directory = workspaceCreationTarget() { createWorkspaceDefault(.folder, in: directory) } }

  func createWorkspaceDefault(_ kind: WorkspaceEntryKind, in folder: URL) {
    do {
      let target = uniqueWorkspaceTarget(folder, stem: NativeLanguage.text(kind == .document ? "未命名文档" : "新建文件夹"),
        ext: kind == .document ? "kangaroo" : "")
      let created = try createWorkspaceEntry(kind, named: target.lastPathComponent, in: folder)
      beginWorkspaceInlineRename(created)
    } catch { show(error) }
  }

  func beginWorkspaceInlineRename(_ url: URL) {
    guard !isWorkspaceTrash(url), !isWorkspaceDiary(url), let entry = WorkspaceFiles.entry(url) else { return }
    endWorkspaceInlineRename()
    revealWorkspaceEntry(url)
    guard let row = workspaceRow(url) else { return }
    workspaceInlineRename = AttachmentNameEditor(label: row, name: entry.name, leadingInset: row.rowIndent + 25,
      selectWholeName: true, commit: { [weak self] name in
        guard let self else { return }
        self.endWorkspaceInlineRename()
        self.performAfterAutomaticSaves {
          do {
            _ = try self.renameWorkspaceEntry(url, name: name)
          } catch {
            self.show(error)
            self.beginWorkspaceInlineRename(url)
          }
        }
      }, cancel: { [weak self] in
        self?.endWorkspaceInlineRename()
        self?.reloadWorkspaceTree(reveal: url)
        if let self, let row = self.workspaceRow(url) { self.window.makeFirstResponder(row) }
      })
  }

  func endWorkspaceInlineRename() {
    workspaceInlineRename?.dismiss()
    workspaceInlineRename = nil
  }
}
