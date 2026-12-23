import Darwin
import Foundation

/// A fixed deletion set. Recovery never recursively removes a newly arrived file.
enum TrashRemoval {
  private struct Entry: Codable, Equatable {
    let path: String
    let directory: Bool
    let identity: String
    let hash: String?
  }
  private struct Journal: Codable {
    let version: Int
    let roots: [String]
    let entries: [Entry]
  }
  static let journalPath = "回收站/.native-recovery/removal.json"
  private static func valid(_ path: String) -> Bool {
    path.hasPrefix("回收站/") && path != "回收站/.meta"
      && path != "回收站/.native-recovery" && !path.hasPrefix("回收站/.native-recovery/")
      && !path.split(separator: "/", omittingEmptySubsequences: false).contains {
        $0.isEmpty || $0 == "." || $0 == ".."
      }
  }
  private static func url(_ path: String, root: URL) throws -> URL {
    guard valid(path) else { throw BundleFailure("永久删除记录包含不合法的路径。") }
    return try BundleStore.safeURL(path, in: root)
  }
  private static func entry(_ path: String, root: URL) throws -> Entry? {
    let file = try url(path, root: root)
    let attrs: [FileAttributeKey: Any]
    do { attrs = try FileManager.default.attributesOfItem(atPath: file.path) } catch let error
      as CocoaError where error.code == .fileReadNoSuchFile
    { return nil }
    let type = attrs[.type] as? FileAttributeType
    guard type == .typeRegular || type == .typeDirectory else {
      throw BundleFailure("回收站包含符号链接或特殊文件，未删除。")
    }
    return Entry(
      path: path, directory: type == .typeDirectory,
      identity: "\(attrs[.systemNumber] ?? ""):\(attrs[.systemFileNumber] ?? "")",
      hash: type == .typeRegular ? BundleStore.hash(try Data(contentsOf: file)) : nil)
  }
  private static func inventory(_ paths: [String], root: URL) throws -> [Entry] {
    var entries: [Entry] = []
    func visit(_ path: String) throws {
      guard let item = try entry(path, root: root) else { return }
      entries.append(item)
      if item.directory {
        for child in try FileManager.default.contentsOfDirectory(atPath: url(path, root: root).path)
          .sorted()
        {
          try visit(path + "/" + child)
        }
      }
    }
    for path in paths { try visit(path) }
    return entries
  }
  static func commit(_ roots: [String], in root: URL, afterStep: ((Int) throws -> Void)?) throws {
    guard !roots.isEmpty else { return }
    let journal = Journal(version: 1, roots: roots, entries: try inventory(roots, root: root))
    try validate(journal)
    let file = try BundleStore.safeURL(journalPath, in: root)
    guard !FileManager.default.fileExists(atPath: file.path) else {
      throw BundleFailure("有尚未完成的永久删除操作。")
    }
    try BundleStore.atomicWrite(JSONEncoder().encode(journal), to: file)
    try afterStep?(-1)
    try finish(journal, in: root, afterStep: afterStep)
    try FileManager.default.removeItem(at: file)
    sync(file.deletingLastPathComponent())
  }
  static func recover(in root: URL) throws {
    let file = try BundleStore.safeURL(journalPath, in: root)
    guard FileManager.default.fileExists(atPath: file.path) else { return }
    let journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: file))
    try finish(journal, in: root, afterStep: nil)
    try FileManager.default.removeItem(at: file)
    sync(file.deletingLastPathComponent())
  }
  private static func validate(_ journal: Journal) throws {
    guard journal.version == 1, !journal.roots.isEmpty,
      Set(journal.roots).count == journal.roots.count,
      Set(journal.entries.map(\.path)).count == journal.entries.count,
      journal.roots.allSatisfy(valid),
      journal.entries.allSatisfy({ item in
        valid(item.path) && !item.identity.isEmpty
          && (item.directory ? item.hash == nil : item.hash?.count == 64)
          && journal.roots.contains { item.path == $0 || item.path.hasPrefix($0 + "/") }
      }),
      !journal.roots.contains(where: { a in
        journal.roots.contains { b in a != b && a.hasPrefix(b + "/") }
      })
    else { throw BundleFailure("永久删除恢复记录不合法。") }
  }
  private static func finish(_ journal: Journal, in root: URL, afterStep: ((Int) throws -> Void)?)
    throws
  {
    try validate(journal)
    let originals = Dictionary(uniqueKeysWithValues: journal.entries.map { ($0.path, $0) })
    // Missing entries are already deleted; changed or new entries are foreign data.
    for current in try inventory(journal.roots, root: root) {
      guard originals[current.path] == current else {
        throw BundleFailure("回收站内容发生外部变化，已停止永久删除并保留恢复记录。")
      }
    }
    let ordered = journal.entries.sorted {
      let a = $0.path.split(separator: "/").count
      let b = $1.path.split(separator: "/").count
      return a == b ? $0.path < $1.path : a > b
    }
    for (index, item) in ordered.enumerated() {
      guard let current = try entry(item.path, root: root) else { continue }
      guard current == item else { throw BundleFailure("回收站文件已被替换，未删除新文件。") }
      let target = try url(item.path, root: root)
      // rmdir fails on a newly added child; no recursive force-delete is used.
      let result = item.directory ? rmdir(target.path) : unlink(target.path)
      guard result == 0 else { throw BundleFailure("永久删除失败：\(String(cString: strerror(errno)))") }
      sync(target.deletingLastPathComponent())
      try afterStep?(index)
    }
  }
  private static func sync(_ folder: URL) {
    let fd = open(folder.path, O_RDONLY)
    if fd >= 0 {
      _ = fsync(fd)
      close(fd)
    }
  }
}
