import AppKit
import KangarooCore

enum WorkspaceEntryKind { case folder, document }

extension NativeApp {
  func workspaceDirectory(_ url: URL) throws -> URL {
    guard let workspace else { throw BundleFailure("请先打开工作空间。") }
    let directory = try WorkspaceFiles.checked(url, in: workspace, allowRoot: true)
    try requireOutsideDrafts(directory)
    guard WorkspaceFiles.entry(directory)?.kind == .directory,
      !isWorkspaceTrash(directory), !isWorkspaceDiary(directory) else {
      throw BundleFailure(isWorkspaceDiary(directory) ? "Dairy 是日记专用文件夹。" : "请选择普通工作空间文件夹。")
    }
    return directory
  }

  func workspaceCreationTarget() -> URL? {
    guard let workspace else { return nil }
    guard let selectedWorkspaceEntry else { return workspace }
    let target = WorkspaceFiles.entry(selectedWorkspaceEntry)?.kind == .directory
      ? selectedWorkspaceEntry : selectedWorkspaceEntry.deletingLastPathComponent()
    return isWorkspaceTrash(target) ? workspace : target
  }

  func workspaceName(_ value: String, document: Bool) throws -> String {
    var name = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if document {
      for suffix in [".kangaroo", ".textbundle"] where name.lowercased().hasSuffix(suffix) {
        name.removeLast(suffix.count)
        break
      }
    }
    guard !name.isEmpty, !name.hasPrefix("."), name != WorkspaceFiles.trash,
      name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil else {
      throw BundleFailure("请输入有效名称。名称不能以点开头，也不能包含路径分隔符。")
    }
    let filename = name + (document ? ".kangaroo" : "")
    guard filename.utf8.count <= 255 else { throw BundleFailure("名称太长，请缩短后再试。") }
    return filename
  }

  func uniqueWorkspaceTarget(_ directory: URL, stem: String, suffix: String = "", ext: String = "") -> URL {
    let fm = FileManager.default
    var number = 1
    while true {
      let term = number == 1 ? "" : " \(number)"
      let name = stem + suffix + term + (ext.isEmpty ? "" : "." + ext)
      let target = directory.appendingPathComponent(name)
      if (try? fm.attributesOfItem(atPath: target.path)) == nil { return target }
      number += 1
    }
  }

  @discardableResult func createWorkspaceEntry(_ kind: WorkspaceEntryKind, named name: String, in folder: URL) throws -> URL {
    let directory = try workspaceDirectory(folder)
    let filename = try workspaceName(name, document: kind == .document)
    guard folder.path != workspace?.path || filename != WorkspaceFiles.diary else {
      throw BundleFailure("Dairy 是日记专用文件夹。")
    }
    let target = directory.appendingPathComponent(filename, isDirectory: true)
    let manager = FileManager.default
    if kind == .folder {
      try manager.createDirectory(at: target, withIntermediateDirectories: false)
    } else {
      let staging = directory.appendingPathComponent(".kangaroo-tree-new-" + UUID().uuidString)
      try manager.createDirectory(at: staging, withIntermediateDirectories: false)
      defer { try? manager.removeItem(at: staging) }
      let bundle = staging.appendingPathComponent(filename, isDirectory: true)
      let store = try BundleStore.create(at: bundle)
      let title = target.deletingPathExtension().lastPathComponent
      try store.save(BundleStore.document(.emptyDocument, titled: title))
      try store.updateWorkspaceMetadata(title: title)
      try WorkspaceFiles.moveExclusive(bundle, to: target)
    }
    recordWorkspaceArrival(target)
    revealWorkspaceEntry(target)
    return target
  }

  @discardableResult func relocateWorkspaceEntry(_ source: URL, to target: URL, retitle: Bool = false) throws -> URL {
    guard let workspace else { throw BundleFailure("请先打开工作空间。") }
    let source = try WorkspaceFiles.checked(source, in: workspace)
    guard let entry = WorkspaceFiles.entry(source), entry.kind != .file,
      !isWorkspaceTrash(source), source.path != workspace.appendingPathComponent(WorkspaceFiles.diary).path,
      !retitle || !isWorkspaceDiary(source) else { throw BundleFailure("此项目不能移动或重命名。") }
    let destination = try workspaceDirectory(target.deletingLastPathComponent()).appendingPathComponent(target.lastPathComponent)
    if destination.path == source.path { return source }
    guard !WorkspaceFiles.contains(destination, in: source), !isWorkspaceDiary(destination) else {
      throw BundleFailure("不能移动到项目内部或日记专用目录。")
    }
    let movingSessions = sessions.filter { !$0.isUntitled && WorkspaceFiles.contains($0.store.url, in: source) }
    for session in movingSessions { try requireAutomaticSaveFinished(session) }
    let refreshCurrent = current.map { session in movingSessions.contains { $0 === session } } ?? false
    if refreshCurrent { captureTabState() }
    let store = try retitle && entry.kind == .bundle && !LegacyImport.requiresImport(source)
      ? movingSessions.first(where: { $0.store.url.path == source.path })?.store ?? BundleStore(url: source) : nil
    var renamedStore: BundleStore?
    do {
      try WorkspaceFiles.moveExclusive(source, to: destination)
      if let store, store.warning == nil {
        let relocated = store.relocated(to: destination)
        do { try relocated.updateWorkspaceMetadata(title: destination.deletingPathExtension().lastPathComponent) }
        catch {
          try WorkspaceFiles.moveExclusive(destination, to: source)
          throw error
        }
        renamedStore = relocated
      }
    } catch {
      if refreshCurrent { restoreTabState() }
      throw error
    }
    for session in movingSessions {
      let next = destination.path + session.store.url.path.dropFirst(source.path.count)
      let url = URL(fileURLWithPath: next, isDirectory: !session.store.isMarkdownFile)
      session.store = (renamedStore?.url.path == url.path ? renamedStore : nil) ?? session.store.relocated(to: url)
      session.automaticSaveError = nil
    }
    remapWorkspacePaths(source, to: destination)
    if source.deletingLastPathComponent().path != destination.deletingLastPathComponent().path {
      recordWorkspaceArrival(destination)
    }
    persistPinnedTabs()
    if refreshCurrent {
      if let mediaPreview, movingSessions.contains(where: { $0 === mediaPreview.session }) { mediaPreview.close() }
      render()
      restoreTabState()
      if let current { scheduleAutomaticSave(current) }
    } else { renderTabs() }
    revealWorkspaceEntry(destination)
    return destination
  }

  @discardableResult func renameWorkspaceEntry(_ path: URL, name: String) throws -> URL {
    guard let entry = WorkspaceFiles.entry(path) else { throw BundleFailure("项目已不存在。") }
    let bundled = entry.kind == .bundle
    let file = try workspaceName(name, document: bundled)
    return try relocateWorkspaceEntry(path, to: path.deletingLastPathComponent().appendingPathComponent(file), retitle: true)
  }

  @discardableResult func copyWorkspaceEntry(_ source: URL, into folder: URL, anchor: URL? = nil, after: Bool = true) throws -> URL {
    guard let workspace, let entry = WorkspaceFiles.entry(source),
      source.path != workspace.appendingPathComponent(WorkspaceFiles.diary).path,
      source.path != workspace.appendingPathComponent(WorkspaceFiles.trash).path
    else { throw BundleFailure("此项目不能复制。") }
    var folder = try workspaceDirectory(folder)
    if entry.kind != .file && WorkspaceFiles.contains(folder, in: source) {
      folder = try workspaceDirectory(source.deletingLastPathComponent())
    }
    if WorkspaceFiles.contains(source, in: workspace) {
      _ = try WorkspaceFiles.checked(source, in: workspace)
    }
    let stem = entry.kind == .file ? source.deletingPathExtension().lastPathComponent : entry.name
    let ext = entry.kind == .bundle ? "kangaroo" : entry.kind == .directory ? "" : source.pathExtension
    let target = uniqueWorkspaceTarget(folder, stem: stem, suffix: " copy", ext: ext)
    if entry.kind == .bundle && (source.pathExtension.lowercased() != "kangaroo" || LegacyImport.requiresImport(source)) {
      _ = try LegacyImport.importDocument(from: source, to: target)
    } else {
      try WorkspaceFiles.copy(entry, to: target)
    }
    recordWorkspaceArrival(target, anchor: anchor, after: after)
    revealWorkspaceEntry(target)
    return target
  }

  func importWorkspaceBundles(_ urls: [URL], into folder: URL) throws {
    let folder = try workspaceDirectory(folder)
    var imported = Set<URL>()
    for url in urls where imported.insert(url).inserted {
      guard let document = WorkspaceFiles.entry(url), document.kind == .bundle else { continue }
      let target = uniqueWorkspaceTarget(folder, stem: document.name, ext: "kangaroo")
      if url.pathExtension.lowercased() == "kangaroo" && !LegacyImport.requiresImport(url) {
        try WorkspaceFiles.copy(document, to: target, reseedIdentity: false)
      } else {
        _ = try LegacyImport.importDocument(from: url, to: target)
      }
      recordWorkspaceArrival(target)
    }
    expandWorkspaceAncestors(of: folder.appendingPathComponent("preview"))
    reloadWorkspaceTree()
  }

  @discardableResult func trashWorkspaceEntry(_ url: URL, decision: ((Session) -> TabCloseDecision)? = nil) throws -> TrashItem? {
    guard let workspace else { return nil }
    let url = try WorkspaceFiles.checked(url, in: workspace, allowRoot: true)
    guard !isWorkspaceTrash(url), url.path != workspace.appendingPathComponent(WorkspaceFiles.diary).path,
      let entry = WorkspaceFiles.entry(url), entry.kind != .file else { return nil }
    let targets = sessions.filter { !$0.isUntitled && WorkspaceFiles.contains($0.store.url, in: url) }
    guard try closeSessions(targets, remember: false, decision: decision) else { return nil }
    let isRoot = url.path == workspace.path
    let store = TrashStore(root: isRoot ? url.deletingLastPathComponent() : workspace)
    let item = try store.trashWorkspaceEntry(url, isBundle: entry.kind == .bundle)
    remapWorkspacePaths(url, to: nil)
    if isRoot { setWorkspaceRoot(nil) }
    else { reloadWorkspaceTree() }
    return item
  }

  func workspaceTrashItem(at url: URL) -> TrashItem? {
    guard let workspace else { return nil }
    return (try? TrashStore(root: workspace).items())?.first {
      URL(fileURLWithPath: $0.metadata["payloadPath"].string).resolvingSymlinksInPath() == url.resolvingSymlinksInPath()
    }
  }
}
