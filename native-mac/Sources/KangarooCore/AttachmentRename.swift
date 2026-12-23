import Darwin
import Foundation

/// One same-directory rename, coupled to the document commit marker. No copy,
/// overwrite or deletion is used: inode identities and unknown files survive.
public struct AttachmentRename: Codable {
  public let source: String
  public let destination: String
  let contents: [String: String]

  public static func prepare(from source: String, to destination: String, in root: URL) throws
    -> AttachmentRename
  {
    try validatePaths(source, destination)
    let before = try snapshot(BundleStore.safeURL(source, in: root))
    guard let before, try snapshot(BundleStore.safeURL(destination, in: root)) == nil else {
      throw BundleFailure("附件不存在，或已存在同名项目。")
    }
    return AttachmentRename(source: source, destination: destination, contents: before)
  }
  public static func destination(for source: String, name: String) throws -> String {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
      !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
      name.utf8.count <= 255
    else { throw BundleFailure("名称不能为空、包含斜杠或控制字符，也不能超过 255 字节。") }
    let destination = (source as NSString).deletingLastPathComponent + "/" + name
    if destination != source { try validatePaths(source, destination) }
    return destination
  }
  static func validatePaths(_ source: String, _ destination: String) throws {
    for path in [source, destination] {
      guard path.hasPrefix("attachments/"),
        try DocumentAssets.relativePath(DocumentAssets.encodedPath(path)) == path
      else {
        throw BundleFailure("只能重命名文档 attachments 内的附件。")
      }
    }
    guard source != destination,
      (source as NSString).deletingLastPathComponent
        == (destination as NSString).deletingLastPathComponent
    else {
      throw BundleFailure("这里只支持重命名附件，不支持移动到别的目录。")
    }
  }
  static func snapshot(_ url: URL) throws -> [String: String]? {
    let attributes: [FileAttributeKey: Any]
    do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) } catch let error
      as CocoaError where error.code == .fileReadNoSuchFile
    { return nil }
    let type = attributes[.type] as? FileAttributeType
    guard type == .typeRegular || type == .typeDirectory else {
      throw BundleFailure("不能重命名符号链接或特殊文件。")
    }
    var result =
      type == .typeDirectory
      ? try BundleDestination.inventory(url)! : ["": BundleStore.hash(try Data(contentsOf: url))]
    // Names with NUL are impossible on disk, so this key cannot alias a child.
    result["\0identity"] =
      "\(attributes[.systemNumber] ?? ""):\(attributes[.systemFileNumber] ?? "")"
    return result
  }
  func validate(mainFiles: [String]) throws {
    try Self.validatePaths(source, destination)
    guard contents[""] != nil, contents["\0identity"] != nil,
      !mainFiles.contains(where: { file in
        [source, destination].contains {
          file == $0 || file.hasPrefix($0 + "/") || $0.hasPrefix(file + "/")
        }
      })
    else {
      throw BundleFailure("附件重命名与文档文件冲突。")
    }
  }
  /// false = before, true = after; anything else is an external conflict.
  public func state(in root: URL) throws -> Bool {
    let a = try Self.snapshot(BundleStore.safeURL(source, in: root))
    let b = try Self.snapshot(BundleStore.safeURL(destination, in: root))
    if a == contents && b == nil { return false }
    if a == nil && b == contents { return true }
    throw BundleFailure("附件在重命名期间发生变化，已保留文件与恢复记录。")
  }
  public func apply(in root: URL, reverse: Bool = false) throws {
    try Self.validatePaths(source, destination)
    guard try state(in: root) == reverse else { throw BundleFailure("附件重命名状态已改变。") }
    let a = try BundleStore.safeURL(reverse ? destination : source, in: root)
    let b = try BundleStore.safeURL(reverse ? source : destination, in: root)
    guard renamex_np(a.path, b.path, UInt32(RENAME_EXCL)) == 0 else {
      throw BundleFailure("无法重命名附件：\(String(cString: strerror(errno)))")
    }
    let fd = open(a.deletingLastPathComponent().path, O_RDONLY)
    if fd >= 0 {
      _ = fsync(fd)
      close(fd)
    }
    guard try state(in: root) != reverse else { throw BundleFailure("附件重命名校验失败。") }
  }
}
