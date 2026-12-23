import AppKit
import KangarooCore

extension NativeApp {
  func workspaceTreeChecks() throws {
    let before = sessions, index = activeIndex
    let previousRoot = workspace, previousEntry = selectedWorkspaceEntry
    let previousOrder = workspaceOrder, previousExpanded = expandedWorkspaceFolders
    let selection = selection()
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent("kangaroo-workspace-check-" + UUID().uuidString)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    let root = directory.appendingPathComponent("工作空间")
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    let board = NSPasteboard.withUniqueName()
    defer {
      endWorkspaceInlineRename()
      board.releaseGlobally()
      sessions = before
      activeIndex = index
      workspace = previousRoot
      selectedWorkspaceEntry = previousEntry
      workspaceOrder = previousOrder
      expandedWorkspaceFolders = previousExpanded
      reloadWorkspaceTree()
      render()
      restoreSelection(selection)
      try? fm.removeItem(at: directory)
    }
    func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try condition() else { throw BundleFailure("Workspace tree: " + label) }
    }
    func names(_ folder: URL) -> [String] { workspaceEntries(in: folder).map { $0.url.lastPathComponent } }
    func path(_ name: String, under parent: URL) -> URL { parent.appendingPathComponent(name) }

    try workspaceRestoreChecks(in: directory, alternate: root)
    setWorkspaceRoot(root)
    guard let root = workspace else { throw BundleFailure("Workspace did not open") }
    try check(names(root) == ["Dairy", "回收站"], "original reserved directories are present")
    let alias = path("工作空间别名", under: directory)
    try fm.createSymbolicLink(at: alias, withDestinationURL: root)
    let externalFolder = path("外部新增", under: root)
    let renamedExternalFolder = path("外部改名", under: root)
    let watcher = WorkspaceWatch(root: alias) { [weak self] in self?.reloadWorkspaceTree() }
    defer { watcher.stop() }
    func awaitTreeChange(_ condition: () -> Bool) -> Bool {
      let deadline = Date().addingTimeInterval(4)
      while !condition() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.03))
      }
      return condition()
    }
    try fm.createDirectory(at: externalFolder, withIntermediateDirectories: false)
    try check(awaitTreeChange { workspaceRow(externalFolder) != nil }, "an external folder appears through a watched alias")
    try fm.moveItem(at: externalFolder, to: renamedExternalFolder)
    try check(awaitTreeChange { workspaceRow(renamedExternalFolder) != nil && workspaceRow(externalFolder) == nil },
      "an external rename refreshes both rows")
    watcher.stop()
    try fm.removeItem(at: renamedExternalFolder)
    refreshWorkspace()
    workspaceHeaderButtons[1].performClick(nil)
    let unnamedFolder = path("新建文件夹", under: root)
    try check(workspaceInlineRename?.field.stringValue == "新建文件夹" && workspaceRow(unnamedFolder) != nil,
      "folder toolbar creates its default name and starts inline renaming")
    if let editor = workspaceInlineRename {
      try checkRenameMouseEditing(editor, originalName: "新建文件夹", location: "workspace folder")
    }
    workspaceInlineRename?.field.stringValue = "分类"
    workspaceInlineRename?.submit()
    let category = path("分类", under: root)
    try check(workspaceInlineRename == nil && workspaceRow(category) != nil, "inline Return commits a folder rename")

    let originalTab = current
    workspaceHeaderButtons[0].performClick(nil)
    try check(workspaceInlineRename?.field.stringValue == "未命名文档" && current === originalTab,
      "new workspace document enters inline rename before opening")
    if let editor = workspaceInlineRename {
      try checkRenameMouseEditing(editor, originalName: "未命名文档", location: "workspace document")
    }
    workspaceInlineRename?.field.stringValue = "笔记"
    workspaceInlineRename?.submit()
    let note = path("笔记.kangaroo", under: category)
    let original = try BundleStore(url: note)
    try check(original.manifest["title"].string == "笔记" && original.originalDocument.children.first?.type == "heading",
      "rename updates display metadata while retaining the document body")
    try check(DocumentModel.plainText(original.originalDocument.children).contains("未命名文档"),
      "rename preserves the original heading like the desktop version")

    let extra2 = try createWorkspaceEntry(.folder, named: "归档 2", in: root)
    let extra10 = try createWorkspaceEntry(.folder, named: "归档 10", in: root)
    try check(names(root).firstIndex(of: extra2.lastPathComponent)! < names(root).firstIndex(of: extra10.lastPathComponent)!,
      "ascending sort compares numeric runs")
    setWorkspaceSort(.nameDescending, for: root)
    try check(names(root).firstIndex(of: extra2.lastPathComponent)! > names(root).firstIndex(of: extra10.lastPathComponent)!
      && names(root).last == WorkspaceFiles.trash, "descending order keeps trash at bottom")
    setWorkspaceSort(.manual, for: root)
    try check(reorderWorkspaceEntry(extra10, relativeTo: extra2, after: true), "manual order accepts sibling reorder")
    try check(names(root).firstIndex(of: extra10.lastPathComponent)! > names(root).firstIndex(of: extra2.lastPathComponent)!,
      "manual order is represented in the visible tree")

    openWorkspaceDocument(note)
    guard let session = current, session.store.url.path == note.path else { throw BundleFailure("Missing test workspace tab") }
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 2, length: 0)))
    focused?.insertText("未保存的编辑", replacementRange: NSRange(location: NSNotFound, length: 0))
    let edited = session.document
    let noteID = session.store.manifest["documentId"]
    let moved = path(note.lastPathComponent, under: extra2)
    let collision = try BundleStore.create(at: moved)
    do {
      _ = try relocateWorkspaceEntry(note, to: moved)
      throw BundleFailure("Workspace move overwrote an existing document")
    } catch {
      let stillThere = try BundleStore(url: moved)
      try check(stillThere.manifest["documentId"] == collision.manifest["documentId"]
        && current === session && session.store.url.path == note.path && session.document == edited,
        "collision leaves both open and existing documents untouched")
    }
    try fm.removeItem(at: moved)
    board.clearContents()
    board.writeObjects([try dragBoardItem(note, copy: false)])
    guard let move = planWorkspaceDrop(board, onto: WorkspaceFiles.entry(extra2)) else {
      throw BundleFailure("Workspace folder did not accept move")
    }
    try commitWorkspaceDrop(move)
    try check(current === session && session.store.url.path == moved.path && session.document == edited && session.dirty
      && !fm.fileExists(atPath: note.path), "dragging a dirty open document rebinds its live tab")
    _ = try saveSession(session)
    let movedStore = try BundleStore(url: moved)
    try check(movedStore.manifest["documentId"] == noteID && movedStore.originalDocument == edited,
      "saving after movement follows the new path and keeps identity")

    let renamed = try renameWorkspaceEntry(extra2, name: "已归档")
    let renamedNote = path(moved.lastPathComponent, under: renamed)
    try check(session.store.url.path == renamedNote.path && workspaceRow(renamed) != nil, "parent rename follows descendant tabs")
    selectedWorkspaceEntry = renamedNote
    copyWorkspaceSelection(to: board)
    try check(WorkspaceDragEntry.load(board)?.path == renamedNote.path && board.string(forType: .string) == renamedNote.path,
      "workspace clipboard contains compatible payload and path")
    selectedWorkspaceEntry = extra10
    pasteWorkspaceSelection(from: board)
    let duplicate = path("笔记 copy.kangaroo", under: extra10)
    let copied = try BundleStore(url: duplicate)
    try check(copied.originalDocument == edited && copied.manifest["documentId"] != noteID
      && copied.manifest["revision"].int == 1, "paste duplicates rich content with a fresh identity")
    let folderCopy = try copyWorkspaceEntry(renamed, into: root, anchor: renamed)
    let nestedCopy = try BundleStore(url: path(renamedNote.lastPathComponent, under: folderCopy))
    try check(nestedCopy.manifest["documentId"] != noteID && nestedCopy.originalDocument == edited,
      "recursive copy reseeds every document identity")

    let external = directory.appendingPathComponent("旧包")
    try fm.createDirectory(at: external, withIntermediateDirectories: false)
    try Data("# 旧包\n\n原有附件位置\n".utf8).write(to: path("text.md", under: external))
    board.clearContents()
    board.writeObjects([external as NSURL])
    guard let incoming = planWorkspaceDrop(board, onto: WorkspaceFiles.entry(extra10)) else {
      throw BundleFailure("Workspace rejected an extensionless TextBundle")
    }
    try commitWorkspaceDrop(incoming)
    let imported = try BundleStore(url: path("旧包.kangaroo", under: extra10))
    try check(DocumentModel.plainText(imported.originalDocument.children).contains("原有附件位置"), "Finder drop imports legacy bundles")
    let legacy = path("历史.笔记", under: root)
    try fm.copyItem(at: external, to: legacy)
    let legacyCopy = try copyWorkspaceEntry(legacy, into: extra10)
    let legacyStore = try BundleStore(url: legacyCopy)
    try check(legacyCopy.lastPathComponent == "历史.笔记 copy.kangaroo" && legacyStore.warning == nil
      && DocumentModel.plainText(legacyStore.originalDocument.children).contains("原有附件位置"),
      "copying a legacy package publishes an editable document and preserves dots in its name")

    session.document["pending"] = .bool(true)
    let cancelled = try trashWorkspaceEntry(renamed) { _ in .cancel }
    try check(cancelled == nil && current === session && fm.fileExists(atPath: renamedNote.path),
      "cancelling a dirty-tab close leaves the folder and tab in place")
    guard let deleted = try trashWorkspaceEntry(renamed, decision: { _ in .discard }) else {
      throw BundleFailure("Workspace folder was not recycled")
    }
    let trash = TrashStore(root: root)
    try check(deleted.metadata["type"].string == "folder" && !sessions.contains { $0 === session },
      "folder trash closes its tabs and writes a desktop-compatible record")
    let trashRoot = path(WorkspaceFiles.trash, under: root)
    workspaceRow(trashRoot)?.performClick(nil)
    let payload = URL(fileURLWithPath: deleted.metadata["payloadPath"].string)
    try check(names(trashRoot).contains(payload.lastPathComponent), "expanded trash shows the deleted folder")
    let restored = try trash.restore(deleted)
    try check(try BundleStore(url: path(renamedNote.lastPathComponent, under: restored)).originalDocument == edited,
      "restore brings back the saved document with its contents intact")
    guard let deletedBundle = try trashWorkspaceEntry(duplicate) else { throw BundleFailure("Document was not recycled") }
    try check(deletedBundle.metadata["type"].string == "bundle", "document has the original trash type")
    let alternate = try trash.restore(deletedBundle, toFolder: category)
    try check(alternate.deletingLastPathComponent().path == category.path, "drag restore uses an explicit folder")
    if let purge = try trashWorkspaceEntry(alternate) { try trash.permanentlyDelete([purge]) }
    try check(try trash.items().isEmpty, "permanent delete removes the payload and metadata")

    let forbidden = try? createWorkspaceEntry(.folder, named: "不能创建", in: path(WorkspaceFiles.diary, under: root))
    try check(forbidden == nil, "the original Dairy reservation applies to writes")
    revealWorkspaceEntry(path(renamedNote.lastPathComponent, under: restored))
    collapseWorkspace()
    try check(expandedWorkspaceFolders.isEmpty && workspaceRow(renamedNote) == nil, "collapse keeps only root entries")
    revealWorkspaceEntry(path(renamedNote.lastPathComponent, under: restored))
    try check(workspaceRow(path(renamedNote.lastPathComponent, under: restored)) != nil, "reveal reopens the ancestor chain")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-workspace-tree.png")
    closeWorkspace()
    try check(workspace == nil && workspaceHeaderButtons.allSatisfy(\.isHidden), "close hides tree actions")
    print("PASS workspace tree: inline creation and rename, natural and manual ordering, dirty-tab relocation, conflict safety, copying and legacy import, trash/restore, Dairy protection, external changes, and collapse/reveal.")
  }

  private func workspaceRestoreChecks(in directory: URL, alternate: URL) throws {
    let suite = "KangarooWorkspace." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    let previousPreferences = todoPreferences, previousTrash = trashPreferences
    let previousLanguage = NativeLanguage.current
    todoPreferences = defaults
    trashPreferences = defaults
    defer {
      todoPreferences = previousPreferences
      trashPreferences = previousTrash
      NativeLanguage.current = previousLanguage
      defaults.removePersistentDomain(forName: suite)
    }
    let fm = FileManager.default
    func press(_ code: UInt16, _ characters: String) throws {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
      else { throw BundleFailure("Missing workspace keyboard event") }
      window.sendEvent(event)
    }
    let missing = directory.appendingPathComponent("外接磁盘", isDirectory: true)
    defaults.set(missing.path, forKey: Self.workspacePreference)
    NativeLanguage.current = "zh"
    restoreWorkspaceRoot()
    let close = NSMenuItem(title: "关闭工作空间", action: #selector(closeWorkspace), keyEquivalent: "")
    guard workspace == nil, validateMenuItem(close) else {
      throw BundleFailure("An offline workspace must still allow explicit close")
    }
    closeWorkspace()
    guard !validateMenuItem(close), defaults.object(forKey: Self.workspacePreference) == nil else {
      throw BundleFailure("Closing an offline workspace must forget the path")
    }
    defaults.set(missing.path, forKey: Self.workspacePreference)
    restoreWorkspaceRoot()
    guard workspace == nil, defaults.string(forKey: Self.workspacePreference) == missing.path,
      !fm.fileExists(atPath: missing.path), workspaceHeading.toolTip == missing.path,
      (tree.arrangedSubviews.first as? NSTextField)?.stringValue.contains("暂时无法访问") == true,
      let retry = tree.arrangedSubviews.last as? NSButton, retry.title == "重试"
    else { throw BundleFailure("Offline restore must keep the path and offer a retry without creating a folder") }
    window.makeFirstResponder(workspaceOpenButton)
    try press(48, "\t")
    guard window.firstResponder === retry else { throw BundleFailure("Retry must be reachable from Open workspace") }
    try fm.createDirectory(at: missing, withIntermediateDirectories: false)
    try press(36, "\r")
    guard let available = workspace, available.path == missing.resolvingSymlinksInPath().path else {
      throw BundleFailure("Retry did not open the reconnected workspace")
    }
    let nested = available.appendingPathComponent("ordinary")
    let reserved = [WorkspaceFiles.diary, WorkspaceFiles.trash]
    for name in reserved {
      try fm.createDirectory(at: nested.appendingPathComponent(name), withIntermediateDirectories: true)
      _ = try BundleStore.create(at: available.appendingPathComponent(name + ".kangaroo"))
    }
    expandedWorkspaceFolders = [nested.path, available.appendingPathComponent(WorkspaceFiles.diary).path]
    for language in ["zh", "en"] {
      NativeLanguage.current = language
      reloadWorkspaceTree()
      let titles = language == "en" ? ["Diary", "Recycle Bin"] : ["日记", "回收站"]
      let states = language == "en" ? ["Expanded", "Collapsed"] : ["已展开", "已折叠"]
      for (index, name) in reserved.enumerated() {
        let url = available.appendingPathComponent(name)
        guard let row = workspaceRow(url), row.title == titles[index],
          row.accessibilityLabel() == titles[index], row.accessibilityValue() as? String == states[index],
          row.toolTip == url.path, row.entry?.name == name,
          workspaceRow(nested.appendingPathComponent(name))?.title == name,
          workspaceRow(available.appendingPathComponent(name + ".kangaroo"))?.title == name else {
          throw BundleFailure("Workspace display must localize only reserved root folders: \(name), \(language)")
        }
      }
    }
    guard let header = workspaceHeaderButtons.last, let parent = workspaceRow(nested) else {
      throw BundleFailure("Missing workspace tree keyboard targets")
    }
    selectedWorkspaceEntry = nested
    refreshWorkspaceSelection()
    window.makeFirstResponder(header)
    try press(125, "\u{f701}")
    guard window.firstResponder === parent else { throw BundleFailure("Down must enter the selected workspace row") }
    try press(124, "\u{f703}")
    guard let child = window.firstResponder as? WorkspaceTreeButton,
      child.entry?.url.deletingLastPathComponent().path == nested.path,
      selectedWorkspaceEntry?.path == child.entry?.url.path else {
      throw BundleFailure("Right must enter the first child without opening it")
    }
    try press(123, "\u{f702}")
    guard window.firstResponder === parent else { throw BundleFailure("Left must move focus to parent") }
    try press(123, "\u{f702}")
    guard workspaceRow(nested)?.isExpanded == false, window.firstResponder === workspaceRow(nested) else {
      throw BundleFailure("Closing a workspace folder must preserve keyboard focus")
    }
    try press(124, "\u{f703}")
    try press(48, "\t")
    guard workspaceRow(nested)?.isExpanded == true, window.firstResponder === editorInputTarget else {
      throw BundleFailure("Tab should return from the expanded tree to the editor")
    }
    setWorkspaceRoot(alternate)
    guard defaults.string(forKey: Self.workspacePreference) == alternate.resolvingSymlinksInPath().path else {
      throw BundleFailure("Explicitly switching must replace the remembered workspace")
    }
    closeWorkspace()
    restoreWorkspaceRoot()
    guard workspace == nil, defaults.object(forKey: Self.workspacePreference) == nil else {
      throw BundleFailure("Explicit close must forget the workspace")
    }
    print("PASS workspace launch: offline path retained, retry, explicit switch/close and localized reserved folders.")
  }

  private func dragBoardItem(_ url: URL, copy: Bool) throws -> NSPasteboardItem {
    guard let entry = WorkspaceFiles.entry(url) else { throw BundleFailure("Missing drag fixture") }
    let item = NSPasteboardItem()
    item.setData(try JSONEncoder().encode(WorkspaceDragEntry(entry, copyIntent: copy)), forType: WorkspaceDragEntry.type)
    return item
  }
}
