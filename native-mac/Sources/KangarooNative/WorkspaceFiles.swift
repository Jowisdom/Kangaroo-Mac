import Darwin
import Foundation
import KangarooCore

enum WorkspaceSortMode: String, CaseIterable, Codable {
  case nameAscending = "name-asc"
  case nameDescending = "name-desc"
  case creationAscending = "created-asc"
  case creationDescending = "created-desc"
  case manual

  var title: String {
    switch self {
    case .nameAscending: return "按名称升序"
    case .nameDescending: return "按名称降序"
    case .creationAscending: return "按创建日期升序"
    case .creationDescending: return "按创建日期降序"
    case .manual: return "自由排序"
    }
  }
}

struct WorkspaceFolderOrder: Codable {
  var modes: [String: WorkspaceSortMode] = [:]
  var entries: [String: [String]] = [:]

  func mode(_ folder: URL) -> WorkspaceSortMode { modes[folder.path] ?? .nameAscending }

  mutating func remap(_ source: URL, to target: URL?) {
    func mapped(_ path: String) -> String? {
      guard path == source.path || path.hasPrefix(source.path + "/") else { return path }
      return target.map { $0.path + path.dropFirst(source.path.count) }
    }
    modes = Dictionary(modes.compactMap { path, value in mapped(path).map { ($0, value) } },
      uniquingKeysWith: { first, _ in first })
    entries = Dictionary(entries.compactMap { path, values in
      mapped(path).map { ($0, values.compactMap(mapped)) }
    }, uniquingKeysWith: { first, _ in first })
  }
}

struct WorkspaceEntry {
  enum Kind { case directory, bundle, file }
  let url: URL
  let kind: Kind
  let created: Date
  var name: String {
    if kind == .bundle && ["kangaroo", "textbundle"].contains(url.pathExtension.lowercased()) {
      return url.deletingPathExtension().lastPathComponent
    }
    return url.lastPathComponent
  }
}

enum WorkspaceFiles {
  static let trash = "回收站"
  static let diary = "Dairy"
  static func contains(_ child: URL, in parent: URL) -> Bool {
    child.path == parent.path || child.path.hasPrefix(parent.path == "/" ? "/" : parent.path + "/")
  }
  static func relative(_ child: URL, to root: URL) -> String? {
    guard contains(child, in: root), child.path != root.path else { return nil }
    return String(child.path.dropFirst(root.path == "/" ? 1 : root.path.count + 1))
  }
  static func isBundle(_ url: URL) -> Bool {
    let fm = FileManager.default
    let manifestURL = url.appendingPathComponent("manifest.json")
    if ["text.md", "text.markdown", "document.json"].contains(where: { fm.fileExists(atPath: url.appendingPathComponent($0).path) }) {
      return true
    }
    return url.pathExtension.lowercased() == "kangaroo" && fm.fileExists(atPath: manifestURL.path)
  }
  static func entry(_ url: URL) -> WorkspaceEntry? {
    guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .creationDateKey]),
      values.isSymbolicLink != true else { return nil }
    let kind: WorkspaceEntry.Kind
    if values.isDirectory == true {
      kind = isBundle(url) ? .bundle : .directory
    } else if values.isRegularFile == true {
      kind = .file
    } else { return nil }
    return WorkspaceEntry(url: url, kind: kind, created: values.creationDate ?? .distantPast)
  }
  static func entries(in folder: URL, root: URL, order: WorkspaceFolderOrder) -> [WorkspaceEntry] {
    let trashRoot = root.appendingPathComponent(trash)
    let inTrash = contains(folder, in: trashRoot)
    let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
      options: .skipsHiddenFiles)) ?? []
    let mode = inTrash ? .nameAscending : order.mode(folder)
    let ranks = Dictionary((order.entries[folder.path] ?? []).enumerated().map { ($0.element, $0.offset) },
      uniquingKeysWith: { first, _ in first })
    return urls.compactMap { child in entry(folder.appendingPathComponent(child.lastPathComponent)) }
      .filter { (inTrash || $0.kind != .file) && !(folder.path == trashRoot.path && $0.url.lastPathComponent == "items") }
      .sorted { a, b in
        if a.url.path == trashRoot.path { return false }
        if b.url.path == trashRoot.path { return true }
        switch mode {
        case .manual:
          let left = ranks[a.url.path] ?? Int.max, right = ranks[b.url.path] ?? Int.max
          if left != right { return left < right }
        case .creationAscending, .creationDescending:
          if a.created != b.created { return mode == .creationAscending ? a.created < b.created : a.created > b.created }
        default: break
        }
        let result = a.url.lastPathComponent.compare(b.url.lastPathComponent, options: [.caseInsensitive, .diacriticInsensitive, .numeric],
          locale: Locale(identifier: "zh_Hans_CN"))
        if result == .orderedSame { return a.url.path < b.url.path }
        return mode == .nameDescending ? result == .orderedDescending : result == .orderedAscending
      }
  }

  static func checked(_ url: URL, in root: URL, allowRoot: Bool = false) throws -> URL {
    let target = url.standardizedFileURL
    if target.path == root.path, allowRoot, entry(root)?.kind == .directory { return root }
    guard let relative = relative(target, to: root),
      !relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else {
      throw BundleFailure("请选择当前工作空间内的项目。")
    }
    let checked = try BundleStore.safeURL(relative, in: root)
    var ancestor = checked.deletingLastPathComponent()
    while ancestor.path != root.path {
      if isBundle(ancestor) { throw BundleFailure("请通过文档的附件栏操作包内文件。") }
      ancestor.deleteLastPathComponent()
    }
    return checked
  }
  static func moveExclusive(_ source: URL, to target: URL) throws {
    guard renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
      if errno == EEXIST { throw BundleFailure("已存在同名项目：" + target.lastPathComponent) }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  static func copy(_ source: WorkspaceEntry, to target: URL, reseedIdentity: Bool = true) throws {
    guard !contains(target, in: source.url) else { throw BundleFailure("不能把文件夹复制到自身内部。") }
    let fm = FileManager.default
    let staging = target.deletingLastPathComponent().appendingPathComponent(".kangaroo-tree-copy-" + UUID().uuidString)
    try fm.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: staging) }
    let temporary = staging.appendingPathComponent(target.lastPathComponent)
    try fm.copyItem(at: source.url, to: temporary)
    if reseedIdentity { try reseedBundles(in: temporary) }
    try moveExclusive(temporary, to: target)
  }
  private static func reseedBundles(in url: URL) throws {
    guard let entry = entry(url) else { return }
    if entry.kind == .bundle {
      if !LegacyImport.requiresImport(url) {
        let store = try BundleStore(url: url)
        try store.updateWorkspaceMetadata(reseedIdentity: true)
      } else {
        // Legacy packages have no current bundle identity to reseed. Leave the
        // source format intact until the original import path opens the copy.
        let manifest = url.appendingPathComponent("manifest.json")
        if FileManager.default.fileExists(atPath: manifest.path) {
          let bytes = try Data(contentsOf: BundleStore.safeURL("manifest.json", in: url))
          var value = try JSONDecoder().decode(JSONValue.self, from: bytes)
          value["documentId"] = .string(UUID().uuidString.lowercased())
          value["revision"] = .number(1)
          try value.encoded().write(to: manifest, options: .atomic)
        }
      }
      return
    }
    guard entry.kind == .directory else { return }
    for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
      options: .skipsHiddenFiles) { try reseedBundles(in: child) }
  }
}
