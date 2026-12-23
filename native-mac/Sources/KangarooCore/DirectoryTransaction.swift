import Darwin
import Foundation

struct DirectoryTransaction: Codable {
  let path: String
  let existed: Bool

  static func exists(_ url: URL) throws -> Bool {
    do {
      guard
        try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
          == .typeDirectory
      else {
        throw BundleFailure("附件目录位置不是普通目录：\(url.lastPathComponent)")
      }
      return true
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return false }
  }
  static func prepare(_ paths: Set<String>, root: URL) throws -> [DirectoryTransaction] {
    var all = paths
    for path in paths {
      var parent = (path as NSString).deletingLastPathComponent
      while parent == "attachments" || parent.hasPrefix("attachments/") {
        all.insert(parent)
        parent = (parent as NSString).deletingLastPathComponent
      }
    }
    return try all.sorted { $0.count == $1.count ? $0 < $1 : $0.count < $1.count }.map {
      DirectoryTransaction(path: $0, existed: try exists(BundleStore.safeURL($0, in: root)))
    }
  }
  func create(in root: URL) throws {
    let url = try BundleStore.safeURL(path, in: root)
    guard !existed, !((try? Self.exists(url)) ?? true), mkdir(url.path, 0o755) == 0 else {
      throw BundleFailure("保存时附件目录发生变化：\(path)")
    }
    Self.sync(url.deletingLastPathComponent())
  }
  func rollback(in root: URL) throws {
    let url = try BundleStore.safeURL(path, in: root)
    guard !existed, rmdir(url.path) == 0 else {
      throw BundleFailure("附件目录含有外部修改，已保留恢复记录：\(path)")
    }
    Self.sync(url.deletingLastPathComponent())
  }
  private static func sync(_ url: URL) {
    let fd = open(url.path, O_RDONLY)
    if fd >= 0 {
      _ = fsync(fd)
      close(fd)
    }
  }
  static func verifyNewContents(
    _ directories: [DirectoryTransaction], filePaths: Set<String>, root: URL
  ) throws {
    let expected = filePaths.union(directories.map(\.path))
    for directory in directories where !directory.existed {
      let url = try BundleStore.safeURL(directory.path, in: root)
      guard try exists(url) else { continue }
      let children = try FileManager.default.contentsOfDirectory(
        at: url, includingPropertiesForKeys: nil)
      for child in children where !expected.contains(directory.path + "/" + child.lastPathComponent)
      {
        throw BundleFailure("附件目录出现外部文件，已保留恢复记录：\(directory.path)/\(child.lastPathComponent)")
      }
    }
  }
}
