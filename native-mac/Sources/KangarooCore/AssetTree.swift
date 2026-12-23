import Darwin
import Foundation

/// A directory is explicit, including empty directories. File bytes remain
/// immutable snapshots, so undo and the clipboard do not depend on source files.
public struct AssetTree: Equatable {
  public var files: [String: Data]
  public var directories: Set<String>
  public init(files: [String: Data] = [:], directories: Set<String> = []) {
    self.files = files
    self.directories = directories
  }

  public func validate() throws {
    for name in Set(files.keys).union(directories) {
      guard try DocumentAssets.relativePath(DocumentAssets.encodedPath(name)) == name else {
        throw BundleFailure("附件快照路径无效：\(name)")
      }
      guard !(files[name] != nil && directories.contains(name)) else {
        throw BundleFailure("附件文件与目录重名：\(name)")
      }
      var parent = (name as NSString).deletingLastPathComponent
      while parent.contains("/") {
        guard files[parent] == nil else { throw BundleFailure("附件的父级不是目录：\(name)") }
        parent = (parent as NSString).deletingLastPathComponent
      }
    }
  }

  public func selecting(_ references: Set<String>) throws -> AssetTree {
    try validate()
    let roots = references.intersection(directories)
    func included(_ name: String) -> Bool {
      references.contains(name) || roots.contains { name.hasPrefix($0 + "/") }
    }
    let files = files.filter { included($0.key) }
    let directories = directories.filter { name in
      included(name) || references.contains { $0.hasPrefix(name + "/") }
    }
    return AssetTree(files: files, directories: directories)
  }

  public func subtree(_ path: String) -> AssetTree {
    AssetTree(
      files: files.filter { $0.key == path || $0.key.hasPrefix(path + "/") },
      directories: directories.filter { $0 == path || $0.hasPrefix(path + "/") })
  }

  public func remapped(from source: String, to destination: String) -> AssetTree {
    func path(_ value: String) -> String { destination + value.dropFirst(source.count) }
    let tree = subtree(source)
    return AssetTree(
      files: Dictionary(uniqueKeysWithValues: tree.files.map { (path($0.key), $0.value) }),
      directories: Set(tree.directories.map(path)))
  }

  public mutating func merge(_ tree: AssetTree) throws {
    for (name, bytes) in tree.files {
      if let old = files[name], old != bytes { throw BundleFailure("附件快照内容冲突：\(name)") }
      files[name] = bytes
    }
    directories.formUnion(tree.directories)
    try validate()
  }

  /// Never map the original. A sync client can truncate it after import,
  /// invalidating pages still held by the clipboard or the undo stack.
  private static func snapshotFile(
    _ source: URL, verifyingRoot: Bool = false, checkpoint: ((String) throws -> Void)?
  ) throws -> Data {
    let changed = BundleFailure("读取时原文件发生变化：\(source.lastPathComponent)")
    var initial = stat()
    guard lstat(source.path, &initial) == 0, initial.st_mode & S_IFMT == S_IFREG,
      let count = Int(exactly: initial.st_size), count >= 0 else { throw changed }
    let fd = Darwin.open(source.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? input.close() }
    func matches(_ info: stat) -> Bool {
      info.st_mode & S_IFMT == S_IFREG && info.st_dev == initial.st_dev && info.st_ino == initial.st_ino
        && info.st_size == initial.st_size && info.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec
        && info.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec
        && info.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec
        && info.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec
    }
    var info = stat()
    guard fstat(fd, &info) == 0, matches(info) else { throw changed }
    func stream(_ consume: (Data) throws -> Void) throws {
      var remaining = count
      try AttachmentFileReader.chunks(from: input) { chunk in
        try checkpoint?("chunk")
        guard chunk.count <= remaining else { throw changed }
        try consume(chunk)
        remaining -= chunk.count
      }
      if verifyingRoot { try checkpoint?("verify") }
      guard remaining == 0, fstat(fd, &info) == 0, matches(info),
        lstat(source.path, &info) == 0, matches(info) else { throw changed }
    }
    if count < 16 * 1024 * 1024 {
      var data = Data(capacity: count)
      try stream { data.append($0) }
      return data
    }

    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent(".kangaroo-import-" + UUID().uuidString)
    let out = Darwin.open(temporary.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard out >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let sink = FileHandle(fileDescriptor: out, closeOnDealloc: true)
    defer { try? sink.close() }
    guard unlink(temporary.path) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    // Leave zero-filled blocks sparse, including trailing holes. The final
    // length must be established before touching a single mapped page.
    let zeros = Data(repeating: 0, count: 1024 * 1024)
    var offset: UInt64 = 0
    try stream { chunk in
      offset += UInt64(chunk.count)
      if chunk == zeros.prefix(chunk.count) {
        try sink.seek(toOffset: offset)
      } else {
        try sink.write(contentsOf: chunk)
      }
    }
    try sink.truncate(atOffset: offset)
    try sink.synchronize()
    try checkpoint?("map")
    guard fstat(out, &info) == 0, info.st_size == initial.st_size,
      fstat(fd, &info) == 0, matches(info), lstat(source.path, &info) == 0, matches(info)
    else { throw changed }
    // Data exposes mutable bytes when uniquely held. MAP_PRIVATE gives those
    // writes copy-on-write pages and leaves the backing file untouched.
    guard let mapping = mmap(nil, count, PROT_READ | PROT_WRITE, MAP_PRIVATE, out, 0),
      mapping != MAP_FAILED else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOMEM)
    }
    return Data(bytesNoCopy: mapping, count: count, deallocator: .custom { base, size in
      _ = munmap(base, size)
    })
  }

  /// Read every entry and verify it against both filesystem inventories. Links,
  /// devices and concurrent source modifications are never silently followed.
  public static func read(
    _ source: URL, as destination: String, checkpoint: ((String) throws -> Void)? = nil
  ) throws -> AssetTree {
    try checkpoint?("start")
    let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
    let type = attributes[.type] as? FileAttributeType
    var tree = AssetTree()
    if type == .typeRegular {
      let bytes = try snapshotFile(source, verifyingRoot: true, checkpoint: checkpoint)
      let after = try FileManager.default.attributesOfItem(atPath: source.path)
      for key: FileAttributeKey in [
        .type, .size, .modificationDate, .systemFileNumber, .systemNumber,
      ] {
        guard let beforeValue = attributes[key] as? NSObject,
          let afterValue = after[key] as? NSObject, beforeValue.isEqual(afterValue)
        else {
          throw BundleFailure("读取时原文件发生变化：\(source.lastPathComponent)")
        }
      }
      tree.files[destination] = bytes
    } else if type == .typeDirectory {
      guard
        let before = try BundleDestination.inventory(
          source, checkpoint: { try checkpoint?("scan") })
      else {
        throw BundleFailure("原文件夹不存在。")
      }
      for name in before.keys.sorted() {
        try checkpoint?("entry:" + name)
        let path = name.isEmpty ? destination : destination + "/" + name
        if before[name] == "directory" {
          tree.directories.insert(path)
        } else {
          let bytes = try snapshotFile(BundleStore.safeURL(name, in: source), checkpoint: checkpoint)
          guard BundleStore.hash(bytes) == before[name] else {
            throw BundleFailure("读取时原文件发生变化：\(name)")
          }
          tree.files[path] = bytes
        }
      }
      try checkpoint?("verify")
      guard
        try BundleDestination.inventory(source, checkpoint: { try checkpoint?("scan") }) == before
      else {
        throw BundleFailure("读取时原文件夹发生变化，未导入不完整的副本。")
      }
    } else {
      throw BundleFailure("请选择普通文件或文件夹；符号链接与特殊文件不能作为附件副本。")
    }
    try tree.validate()
    return tree
  }

  /// Materialize into an isolated preview/copy directory, never over an existing
  /// different entry. Session-owned snapshots can safely outlive a source move.
  public func write(into root: URL) throws {
    try validate()
    for name in directories.sorted(by: { $0.count < $1.count }) {
      let target = try BundleStore.safeURL(name, in: root)
      if FileManager.default.fileExists(atPath: target.path) {
        guard
          try FileManager.default.attributesOfItem(atPath: target.path)[.type] as? FileAttributeType
            == .typeDirectory
        else { throw BundleFailure("附件目录位置已被占用：\(name)") }
      } else {
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
      }
    }
    for name in files.keys.sorted() {
      let target = try BundleStore.safeURL(name, in: root)
      if let old = try RecoveryTransaction.currentBytes(target) {
        guard old == files[name] else { throw BundleFailure("附件副本已被修改：\(name)") }
      } else {
        try BundleStore.atomicWrite(files[name]!, to: target)
      }
    }
  }
}

extension DocumentAssets {
  public static func captureTree(_ nodes: [JSONValue], root: URL, staged: AssetTree = AssetTree())
    throws -> AssetTree
  {
    try staged.validate()
    var result = AssetTree()
    for path in try references(in: nodes).sorted(by: { $0.count < $1.count }) {
      if result.files[path] != nil || result.directories.contains(path) { continue }
      if staged.files[path] != nil || staged.directories.contains(path) {
        try result.merge(staged.subtree(path))
      } else {
        try result.merge(AssetTree.read(BundleStore.safeURL(path, in: root), as: path))
      }
    }
    return result
  }

  public static func transplantTree(
    _ nodes: [JSONValue], snapshot: AssetTree, into root: URL,
    staged: AssetTree, sameBundle: Bool
  ) throws -> (nodes: [JSONValue], staged: AssetTree) {
    try snapshot.validate()
    try staged.validate()
    var assets = staged
    var rewritten: [String: String] = [:]
    var copied = Set<String>()
    let paths = try references(in: nodes).sorted {
      $0.count == $1.count ? $0 < $1 : $0.count < $1.count
    }
    for path in paths {
      if let parent = rewritten.keys.filter({
        path.hasPrefix($0 + "/") && snapshot.directories.contains($0)
      }).max(by: { $0.count < $1.count }) {
        rewritten[path] = rewritten[parent]! + path.dropFirst(parent.count)
        if copied.contains(parent) { copied.insert(path) }
        continue
      }
      let source = snapshot.subtree(path)
      guard !source.files.isEmpty || source.directories.contains(path) else {
        // Preserve the old same-document clipboard behavior for file-only payloads.
        if sameBundle,
          FileManager.default.fileExists(atPath: (try BundleStore.safeURL(path, in: root)).path)
        {
          rewritten[path] = path
          continue
        }
        throw BundleFailure("剪贴板缺少附件文件或目录：\(path)。请重新复制。")
      }
      if sameBundle {
        let existing =
          assets.files[path] != nil || assets.directories.contains(path)
          ? assets.subtree(path)
          : (try? AssetTree.read(BundleStore.safeURL(path, in: root), as: path))
        if existing == source {
          rewritten[path] = path
          continue
        }
      }
      let destination = try AttachmentNames.unique(
        filename: (path as NSString).lastPathComponent, root: root, staged: assets.files,
        directories: assets.directories,
        image: !source.directories.contains(path) && AttachmentNames.isImageFilename(path))
      copied.insert(path)
      try assets.merge(source.remapped(from: path, to: destination))
      rewritten[path] = destination
    }
    let mapped = try map(
      nodes,
      copiedReference: { value in
        (try? relativePath(value)).map { copied.contains($0) } ?? false
      }
    ) { reference in
      guard let path = try relativePath(reference), let destination = rewritten[path] else {
        return reference
      }
      return destination == path ? reference : encodedPath(destination)
    }
    return (mapped, assets)
  }
}
