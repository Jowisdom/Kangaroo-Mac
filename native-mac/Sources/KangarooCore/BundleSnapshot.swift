import CryptoKit
import Darwin
import Foundation

// FileHandle bridges its buffers through Foundation. Without an inner pool a
// worker can retain every chunk until all verification passes have finished.
enum AttachmentFileReader {
  static func chunks(from file: FileHandle, _ consume: (Data) throws -> Void) throws {
    while true {
      let consumed = try autoreleasepool { () throws -> Bool in
        guard let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty else { return false }
        try consume(data)
        return true
      }
      if !consumed { return }
    }
  }
}

/// A complete copy could not be made from the original. The editor can offer
/// a separate, explicitly confirmed copy of what remains in memory.
public struct BundleCopyUnavailable: LocalizedError {
  public let missingReferences: [String]
  public var errorDescription: String? {
    missingReferences.isEmpty
      ? "无法安全读取原文档。可将当前正文和内存中的附件另存到新位置。"
      : "原文档缺少附件：\(missingReferences.joined(separator: "、"))"
  }
}

/// A destination token is captured after the user accepts the Save panel. A different
/// tree at commit time must never be overwritten using an older confirmation.
public struct BundleDestination: Equatable {
  let path: String
  let entries: [String: String]?

  public static func inspect(_ url: URL) throws -> BundleDestination {
    try inspect(url, checking: nil)
  }

  public static func inspect(_ url: URL, checking: (() throws -> Void)?) throws -> BundleDestination {
    try checking?()
    let root = url.standardizedFileURL
    if LegacyImport.markdownExtensions.contains(root.pathExtension.lowercased()),
      FileManager.default.fileExists(atPath: root.path) {
      return BundleDestination(path: root.path, entries: ["": BundleStore.hash(try StandaloneMarkdown.read(root))])
    }
    return BundleDestination(path: root.path, entries: try inventory(root, checkpoint: checking))
  }

  static func inventory(_ root: URL, checkpoint: (() throws -> Void)? = nil) throws -> [String:
    String]?
  {
    let fm = FileManager.default
    guard let attrs = try? fm.attributesOfItem(atPath: root.path) else {
      // Distinguish a missing item from inaccessible data.
      if access(root.path, F_OK) != 0 && errno == ENOENT { return nil }
      throw BundleFailure("无法检查目标：\(root.lastPathComponent)")
    }
    guard attrs[.type] as? FileAttributeType == .typeDirectory else {
      throw BundleFailure("目标不是普通文档目录：\(root.lastPathComponent)")
    }
    var result: [String: String] = ["": "directory"]
    func walk(_ folder: URL, _ prefix: String) throws {
      for item in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
        try checkpoint?()
        let relative = prefix + item.lastPathComponent
        let metadata = try fm.attributesOfItem(atPath: item.path)
        let kind = metadata[.type] as? FileAttributeType
        if kind == .typeDirectory {
          result[relative] = "directory"
          try walk(item, relative + "/")
        } else if kind == .typeRegular {
          let handle = try FileHandle(forReadingFrom: item)
          defer { try? handle.close() }
          var digest = SHA256()
          try AttachmentFileReader.chunks(from: handle) { data in
            try checkpoint?()
            digest.update(data: data)
          }
          result[relative] = digest.finalize().map { String(format: "%02x", $0) }.joined()
        } else {
          throw BundleFailure("文档包含符号链接或特殊文件，不能安全复制：\(relative)")
        }
      }
    }
    try walk(root, "")
    return result
  }
}

extension BundleFileConflict {
  /// After an exclusive exchange the temporary path belongs to the displaced
  /// writer. Never swap back over a possibly newer target. Preserve that
  /// writer's bytes beside the target under a discoverable, collision-free name.
  static func preservingDisplacedItem(_ displaced: URL, beside target: URL) -> BundleFileConflict {
    let parent = target.deletingLastPathComponent()
    var stem = ""
    for character in target.deletingPathExtension().lastPathComponent {
      guard stem.utf8.count + String(character).utf8.count <= 160 else { break }
      stem.append(character)
    }
    if stem.hasPrefix(".") || stem.isEmpty { stem = "Kangaroo" }
    for attempt in 0..<4 {
      let suffix = UUID().uuidString.prefix(10)
      let name = attempt == 0 ? "\(stem) (conflict \(suffix))" : "Conflict-\(suffix)"
      let recovery = parent.appendingPathComponent(name + "." + target.pathExtension)
      if renamex_np(displaced.path, recovery.path, UInt32(RENAME_EXCL)) == 0 {
        let fd = Darwin.open(parent.path, O_RDONLY)
        if fd >= 0 { _ = fsync(fd); Darwin.close(fd) }
        return BundleFileConflict(file: target.lastPathComponent, preservedAt: recovery)
      }
    }
    // Permission or mount changes can make even a sibling rename fail.
    // Report the exact remaining path and never unlink it.
    return BundleFileConflict(file: target.lastPathComponent, preservedAt: displaced)
  }
}

extension BundleStore {
  // An uncoordinated sync client can swap the destination immediately after
  // rename. Never reopen and adopt a stranger's document as the clean tab.
  private func verifiedPublication(at target: URL, staged: AssetTree,
    retaining copied: [String: String] = [:]) throws -> BundleStore {
    if !copied.isEmpty {
      // A first save retires the draft's private package. Sidebar-only files,
      // empty folders and unknown resources may exist nowhere else.
      guard let actual = try BundleDestination.inventory(target) else {
        throw BundleFileConflict(file: target.lastPathComponent)
      }
      for (path, digest) in copied where path != documentFile && path != markdownFile && path != "manifest.json" {
        guard actual[path] == digest else { throw BundleFileConflict(file: path) }
      }
    }
    for path in [documentFile, markdownFile, "manifest.json"] {
      guard try RecoveryTransaction.currentBytes(Self.safeURL(path, in: target)) == originals[path] else {
        throw BundleFileConflict(file: path)
      }
    }
    for (path, bytes) in staged.files {
      guard try RecoveryTransaction.currentBytes(Self.safeURL(path, in: target)) == bytes else {
        throw BundleFileConflict(file: path)
      }
    }
    for path in staged.directories {
      guard try DirectoryTransaction.exists(Self.safeURL(path, in: target)) else {
        throw BundleFileConflict(file: path)
      }
    }
    return relocated(to: target)
  }

  /// The source may be gone, contain a different note, or be corrupt. Build
  /// exclusively from the editor snapshot and publish only at a new path.
  /// The caller must explicitly acknowledge missing resources before use.
  public func saveLocalRecoveryCopy(
    _ document: JSONValue, to destination: URL, resources: AssetTree,
    checkpoint: (() throws -> Void)? = nil
  ) throws -> BundleStore {
    if let warning { throw BundleFailure(warning) }
    let target = destination.standardizedFileURL
    let parent = target.deletingLastPathComponent()
    let sourcePath = url.standardizedFileURL.path
    let resolved = parent.resolvingSymlinksInPath().appendingPathComponent(target.lastPathComponent).path
    guard target.pathExtension.lowercased() == "kangaroo", FileManager.default.fileExists(atPath: parent.path),
      ![target.path, resolved].contains(where: { $0 == sourcePath || $0.hasPrefix(sourcePath + "/") }),
      !FileManager.default.fileExists(atPath: target.path)
    else { throw BundleFailure("恢复副本必须使用新的 .kangaroo 路径。") }
    let references = try DocumentAssets.references(in: document.children, allowExternal: true)
    let assets = try resources.selecting(references)
    let staging = parent.appendingPathComponent(".kangaroo-rescue-" + UUID().uuidString)
    let copy = try BundleStore.create(at: staging)
    defer { try? FileManager.default.removeItem(at: staging) }
    try assets.write(into: staging)
    try copy.save(document)
    let verified = try BundleStore(url: staging)
    guard verified.warning == nil && verified.originalDocument == document else {
      throw BundleFailure("恢复副本文档校验失败。")
    }
    try checkpoint?()
    guard renamex_np(staging.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
      throw BundleFailure("无法发布恢复副本，请选择未占用的位置。")
    }
    let fd = Darwin.open(parent.path, O_RDONLY)
    if fd >= 0 { _ = fsync(fd); Darwin.close(fd) }
    return try verified.verifiedPublication(at: target, staged: assets)
  }

  /// An external editor can change only text.md while leaving the manifest
  /// intact. Use those bytes solely to guard copying the attachment tree.
  /// Never adopt this uncommitted generation as an in-place save baseline.
  private func conflictCopySource() throws -> BundleStore {
    guard !isMarkdownFile, warning == nil, !manifest["documentId"].string.isEmpty else {
      throw BundleFailure("无法确认原文档身份。")
    }
    let manifestBytes = try Data(contentsOf: Self.safeURL("manifest.json", in: url))
    guard manifestBytes == originals["manifest.json"] else { return try verifiedDiskVersion() }
    let source = detachedSaveCopy()
    for path in [documentFile, markdownFile] {
      source.originals[path] = try RecoveryTransaction.currentBytes(Self.safeURL(path, in: url))
    }
    return source
  }

  /// Retitle the document directly. Never round-trip the rest of a rich document
  /// through Markdown just because its filename changed.
  public static func document(_ original: JSONValue, titled title: String) -> JSONValue {
    let title = title.replacingOccurrences(of: #"\s+#+\s*$"#, with: "", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return original }
    var result = original
    var nodes = result.children
    if nodes.first?.type == "heading" {
      let content = nodes[0].children
      if content.allSatisfy({ $0.type == "text" }),
        content.map({ $0["text"].string }).joined() == title
      {
        return original
      }
      var text = content.first?.type == "text" ? content[0] : .text(title)
      text["text"] = .string(title)
      nodes[0]["content"] = .array([text])
    } else {
      nodes.insert(
        .object([
          "type": .string("heading"), "attrs": .object(["level": .number(1)]),
          "content": .array([.text(title)]),
        ]), at: 0)
    }
    result["content"] = .array(nodes)
    return result
  }

  /// Builds a complete sibling snapshot and publishes it with one atomic rename.
  /// Existing destinations require an explicit, unchanged snapshot token. Source
  /// data and all unreferenced resources survive, including directory attachments.
  public func saveAs(
    _ document: JSONValue, to target: URL, assets: [String: Data] = [:],
    directories: Set<String> = [],
    replacing expected: BundleDestination? = nil, resolvingConflict: Bool = false,
    preservingExistingHeading: Bool = false, restoringSnapshot: Bool = false,
    allowedMissingReferences: Set<String> = [],
    checkpoint: ((String) throws -> Void)? = nil, afterPublish: (() -> Void)? = nil
  ) throws -> BundleStore {
    if let warning { throw BundleFailure(warning) }
    guard document.type == "doc", case .array = document["content"] else {
      throw BundleFailure("无效的文档结构，无法另存为。")
    }
    let target = target.standardizedFileURL
    let sourcePath = url.resolvingSymlinksInPath().path
    let targetPath = target.resolvingSymlinksInPath().path
    guard sourcePath != targetPath,
      !targetPath.hasPrefix(sourcePath + "/"), !sourcePath.hasPrefix(targetPath + "/")
    else { throw BundleFailure("另存为的位置不能是原文档或原文档的上下级目录。") }
    guard target.pathExtension.lowercased() == "kangaroo" else {
      throw BundleFailure("另存为的文件必须使用 .kangaroo 扩展名。")
    }
    // Recovery snapshots have no inventory of the original's sidebar-only
    // attachments. Even an explicit replacement token cannot authorize losing
    // those files. The exclusive rename below also closes a late-creation race.
    let check = { try checkpoint?(""); return () }
    let destination = try BundleDestination.inspect(target, checking: check)
    if (restoringSnapshot || !allowedMissingReferences.isEmpty) && destination.entries != nil {
      throw BundleFailure("恢复副本必须使用新的 .kangaroo 路径。")
    }
    if destination.entries != nil && expected != destination {
      throw BundleFailure("目标已存在或发生变化，请重新选择并确认替换。")
    }
    if let expected, expected != destination {
      throw BundleFailure("目标在确认后发生变化，未覆盖任何文件。")
    }
    let snapshot: BundleStore
    do {
      guard try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory
      else { throw BundleCopyUnavailable(missingReferences: []) }
      snapshot = resolvingConflict ? try conflictCopySource() : self
    } catch { throw BundleCopyUnavailable(missingReferences: []) }
    // A filename suggestion can be sanitized or truncated. On first save keep
    // authored inline content intact, including marks and non-text nodes.
    let first = document.children.first
    let keepHeading = preservingExistingHeading && first?.type == "heading"
      && first?.children.contains(where: {
        $0.type != "text" || !$0["text"].string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }) == true
    let nextDocument = resolvingConflict || restoringSnapshot || keepHeading ? document : Self.document(
      document, titled: target.deletingPathExtension().lastPathComponent)
    let json = try nextDocument.encoded()
    let markdown = Data(try Markdown.render(nextDocument).utf8)
    let references = try DocumentAssets.references(in: nextDocument.children, allowExternal: restoringSnapshot)
    let parent = target.deletingLastPathComponent()
    let staging = parent.appendingPathComponent(".kangaroo-save-as-" + UUID().uuidString)
    var coordinatorError: NSError?
    var result: Result<BundleStore, Error> = .failure(BundleFailure("无法协调文档副本写入。"))
    NSFileCoordinator().coordinate(
      readingItemAt: url, options: [], writingItemAt: target,
      options: .forReplacing, error: &coordinatorError
    ) { source, destinationURL in
      result = Result {
        // Coordinated URLs may differ in directory hints / escaped spelling
        // while identifying the same path (notably names containing spaces).
        guard source.standardizedFileURL.path == url.path,
          destinationURL.standardizedFileURL.path == target.path
        else {
          throw BundleFailure("文档位置已变化，请重新选择另存为位置。")
        }
        func verifySource() throws {
          for name in [documentFile, markdownFile, "manifest.json"] {
            guard
              try RecoveryTransaction.currentBytes(Self.safeURL(name, in: url)) == snapshot.originals[name]
            else {
              throw BundleFailure("原文档已被其他应用修改，请重新打开后再另存为：\(name)")
            }
          }
        }
        let before: [String: String]
        do {
          try verifySource()
          guard let inventory = try BundleDestination.inventory(url, checkpoint: check) else {
            throw BundleCopyUnavailable(missingReferences: [])
          }
          before = inventory
        } catch let error as CocoaError where error.code == .userCancelled {
          throw error
        } catch { throw BundleCopyUnavailable(missingReferences: []) }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        var ownsStaging = true
        defer { if ownsStaging { try? FileManager.default.removeItem(at: staging) } }
        let expectedCopy = before.filter {
          $0.key != ".native-recovery" && !$0.key.hasPrefix(".native-recovery/")
            && !$0.key.hasPrefix("attachments/.kangaroo-attachment-history-")
        }
        // Files rather than the source directory itself are copied to avoid nesting
        // a snapshot recursively when a destination has been selected incorrectly.
        for name in expectedCopy.keys.sorted() where !name.isEmpty {
          try checkpoint?("copy:" + name)
          let sourceFile = try Self.safeURL(name, in: url)
          let output = try Self.safeURL(name, in: staging)
          if before[name] == "directory" {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
          } else {
            try FileManager.default.copyItem(at: sourceFile, to: output)
          }
        }
        try checkpoint?("verify")
        guard try BundleDestination.inventory(staging, checkpoint: check) == expectedCopy else {
          throw BundleFailure("附件副本校验失败，未替换目标。")
        }
        let stagedAssets = try AssetTree(files: assets, directories: directories).selecting(
          references)
        for name in Set(stagedAssets.files.keys).union(stagedAssets.directories) {
          guard name.hasPrefix("attachments/"), name != documentFile, name != markdownFile else {
            throw BundleFailure("新附件路径无效：\(name)")
          }
          if let existing = before[name], existing != (stagedAssets.files[name].map(Self.hash) ?? "directory") {
            throw BundleCopyUnavailable(missingReferences: [])
          }
        }
        try stagedAssets.write(into: staging)
        var missing = [String]()
        for name in references where !allowedMissingReferences.contains(name) {
          let output = try Self.safeURL(name, in: staging)
          if !FileManager.default.fileExists(atPath: output.path) { missing.append(name) }
        }
        if !missing.isEmpty { throw BundleCopyUnavailable(missingReferences: missing.sorted()) }
        var next = snapshot.manifest
        let timestamp = ISO8601DateFormatter().string(from: Date())
        next["documentId"] = .string(UUID().uuidString.lowercased())
        next["title"] = .string(target.deletingPathExtension().lastPathComponent)
        next["createdAt"] = .string(timestamp)
        next["updatedAt"] = .string(timestamp)
        next["format"] = .string("kangaroo")
        next["formatVersion"] = .number(2)
        next["documentFormat"] = .string("tiptap-json")
        next["revision"] = .number(1)
        next["document"]["file"] = .string(documentFile)
        next["document"]["sha256"] = .string(Self.hash(json))
        next["document"]["revision"] = .number(1)
        next["markdown"]["file"] = .string(markdownFile)
        next["markdown"]["sha256"] = .string(Self.hash(markdown))
        next["markdown"]["generatedFromRevision"] = .number(1)
        try Self.atomicWrite(json, to: Self.safeURL(documentFile, in: staging))
        try Self.atomicWrite(markdown, to: Self.safeURL(markdownFile, in: staging))
        try Self.atomicWrite(next.encoded(), to: staging.appendingPathComponent("manifest.json"))
        let verified = try BundleStore(url: staging)
        guard verified.warning == nil, verified.originalDocument == nextDocument else {
          throw BundleFailure("副本文档验证失败，未替换目标。")
        }
        try checkpoint?("publish")
        try verifySource()
        guard try BundleDestination.inventory(url, checkpoint: check) == before else {
          throw BundleFailure("复制时原文档或附件发生变化，未替换目标。")
        }
        guard try BundleDestination.inspect(target, checking: check) == destination else {
          throw BundleFailure("复制时目标发生变化，未替换目标。")
        }
        try checkpoint?("commit")
        let flags = destination.entries == nil ? UInt32(RENAME_EXCL) : UInt32(RENAME_SWAP)
        guard renamex_np(staging.path, target.path, flags) == 0 else {
          throw BundleFailure("无法原子提交副本（\(String(cString: strerror(errno)))），原文件保持不变。")
        }
        ownsStaging = false
        afterPublish?()
        let fd = Darwin.open(parent.path, O_RDONLY)
        if fd >= 0 {
          _ = fsync(fd)
          Darwin.close(fd)
        }
        do {
          let published = try verified.verifiedPublication(at: target, staged: stagedAssets, retaining: expectedCopy)
          if let original = destination.entries {
            // A non-coordinating sync client may have changed the destination
            // between the last inventory check and RENAME_SWAP.
            guard try BundleDestination.inventory(staging) == original else {
              throw BundleFileConflict(file: target.lastPathComponent)
            }
            try? FileManager.default.removeItem(at: staging)
          }
          return published
        } catch {
          guard destination.entries != nil else { throw error }
          throw BundleFileConflict.preservingDisplacedItem(staging, beside: target)
        }
      }
    }
    if let coordinatorError { throw coordinatorError }
    return try result.get()
  }
}
