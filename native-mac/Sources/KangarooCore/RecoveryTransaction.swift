import Foundation

/// One durable record contains both generations, including absent original files.
/// Recovery only touches files that still match one of those two generations.
struct RecoveryTransaction: Codable {
  struct Entry: Codable {
    let path: String
    let before: Data?
    let after: Data
  }
  let version: Int
  let entries: [Entry]
  let directories: [DirectoryTransaction]?
  let renaming: AttachmentRename?

  static func prepare(
    files: [(String, Data)], originals: [String: Data], root: URL,
    directories: [DirectoryTransaction] = [], renaming: AttachmentRename? = nil
  ) throws -> URL {
    let folder = try BundleStore.safeURL(".native-recovery/" + UUID().uuidString, in: root)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let record = RecoveryTransaction(
      version: renaming != nil ? 4 : !directories.isEmpty ? 3 : files.count == 3 ? 1 : 2,
      entries: files.map { Entry(path: $0.0, before: originals[$0.0], after: $0.1) },
      directories: directories.isEmpty ? nil : directories, renaming: renaming)
    try BundleStore.atomicWrite(
      try JSONEncoder().encode(record), to: folder.appendingPathComponent("transaction.json"))
    return folder
  }

  static func currentBytes(_ target: URL) throws -> Data? {
    // Only a missing file means nil. Permission and I/O errors must abort.
    do { return try Data(contentsOf: target) } catch let error as CocoaError
      where error.code == .fileReadNoSuchFile
    { return nil }
  }

  static func recover(in root: URL) throws -> Bool {
    let directory = try BundleStore.safeURL(".native-recovery", in: root)
    guard FileManager.default.fileExists(atPath: directory.path) else { return false }
    let folders = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil)
    var recovered = false
    for folder in folders.sorted(by: { $0.path < $1.path }) {
      let relative = ".native-recovery/" + folder.lastPathComponent + "/transaction.json"
      let recordURL = try BundleStore.safeURL(relative, in: root)
      // Preserve older backups and abandoned preparations; they are not transactions.
      guard let bytes = try currentBytes(recordURL) else { continue }
      let record = try JSONDecoder().decode(Self.self, from: bytes)
      guard
        record.version == 4 && record.entries.count == 3 && record.renaming != nil
          || record.version == 1 && record.entries.count == 3
          || record.version == 2 && record.entries.count > 3
          || record.version == 3 && record.entries.count >= 3
            && !(record.directories ?? []).isEmpty,
        record.entries.last?.path == "manifest.json"
      else {
        throw BundleFailure("保存恢复记录无效，原文件和备份均已保留。")
      }
      let targets = try record.entries.map { entry -> URL in
        let target = try BundleStore.safeURL(entry.path, in: root)
        guard !target.path.hasPrefix(directory.path + "/") else { throw BundleFailure("恢复路径无效。") }
        return target
      }
      guard Set(targets.map(\.path)).count == record.entries.count else {
        throw BundleFailure("恢复文件路径重复。")
      }
      let main = Array(record.entries.suffix(3))
      let manifest = try JSONDecoder().decode(JSONValue.self, from: main[2].after)
      let document = try JSONDecoder().decode(JSONValue.self, from: main[0].after)
      guard document.type == "doc", case .array = document["content"],
        manifest["document"]["file"].string == main[0].path,
        manifest["markdown"]["file"].string == main[1].path,
        manifest["document"]["sha256"].string == BundleStore.hash(main[0].after),
        manifest["markdown"]["sha256"].string == BundleStore.hash(main[1].after)
      else {
        throw BundleFailure("保存恢复记录校验失败，原文件和备份均已保留。")
      }
      guard record.renaming == nil || record.version == 4 else {
        throw BundleFailure("重命名恢复记录版本无效。")
      }
      try record.renaming?.validate(mainFiles: main.map(\.path))
      let renamed = try record.renaming?.state(in: root)
      let directories = (record.directories ?? []).sorted { $0.path.count < $1.path.count }
      let references =
        [2, 3].contains(record.version)
        ? try DocumentAssets.references(in: document.children) : Set<String>()
      let directoryPaths = Set(directories.map(\.path))
      let referencedDirectories = references.intersection(directoryPaths)
      guard directories.isEmpty || record.version == 3,
        directoryPaths.count == directories.count
      else { throw BundleFailure("目录恢复记录无效。") }
      for item in directories {
        let decodedPath =
          item.path == "attachments"
          ? "attachments" : try DocumentAssets.relativePath(DocumentAssets.encodedPath(item.path))
        let validPath =
          (item.path == "attachments" || item.path.hasPrefix("attachments/"))
          && decodedPath == item.path
        let related =
          references.contains(item.path) || references.contains { $0.hasPrefix(item.path + "/") }
          || referencedDirectories.contains { item.path.hasPrefix($0 + "/") }
        guard validPath, related,
          !record.entries.contains(where: {
            $0.path == item.path || item.path.hasPrefix($0.path + "/")
          })
        else {
          throw BundleFailure("附件目录恢复路径无效，未写入文件。")
        }
      }
      if record.version >= 2 {
        for asset in record.entries.dropLast(3) {
          guard asset.before == nil, asset.path.hasPrefix("attachments/"),
            references.contains(asset.path)
              || referencedDirectories.contains(where: { asset.path.hasPrefix($0 + "/") })
          else {
            throw BundleFailure("附件恢复记录无效，未写入文件。")
          }
        }
      }
      let directoryStates = try directories.map {
        try DirectoryTransaction.exists(BundleStore.safeURL($0.path, in: root))
      }
      for (item, present) in zip(directories, directoryStates) where item.existed && !present {
        throw BundleFailure("保存中断后原有附件目录被移动，已保留恢复记录：\(item.path)")
      }
      try DirectoryTransaction.verifyNewContents(
        directories, filePaths: Set(record.entries.map(\.path)), root: root)
      let current = try targets.map { try currentBytes($0) }
      for (index, entry) in record.entries.enumerated() {
        guard current[index] == entry.before || current[index] == entry.after else {
          throw BundleFailure("保存中断后文件又被外部修改，已保留全部恢复记录，请先处理冲突：\(entry.path)")
        }
      }
      let allBefore =
        zip(current, record.entries).allSatisfy { $0 == $1.before }
        && zip(directories, directoryStates).allSatisfy { $0.existed == $1 }
        && renamed != true
      let allAfter =
        zip(current, record.entries).allSatisfy { $0 == $1.after }
        && directoryStates.allSatisfy { $0 }
        && renamed != false
      if !allBefore && !allAfter {
        // Complete the prepared revision, with the manifest written last.
        if renamed == false { try record.renaming?.apply(in: root) }
        for (item, present) in zip(directories, directoryStates) where !present {
          try item.create(in: root)
        }
        for (index, entry) in record.entries.enumerated() {
          if let renaming = record.renaming, try !renaming.state(in: root) {
            throw BundleFailure("恢复时附件发生变化。")
          }
          guard try currentBytes(targets[index]) == current[index] else {
            throw BundleFailure("恢复期间文件发生变化，已停止写入。")
          }
          if current[index] != entry.after {
            try BundleStore.atomicWrite(entry.after, to: targets[index])
          }
        }
        recovered = true
      }
      try FileManager.default.removeItem(at: folder)
    }
    return recovered
  }
}
