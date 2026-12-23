import CryptoKit
import Darwin
import Foundation

public struct BundleFailure: LocalizedError {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}

public struct BundleFileConflict: LocalizedError {
  public let file: String
  public let preservedAt: URL?
  public init(file: String, preservedAt: URL? = nil) {
    self.file = file
    self.preservedAt = preservedAt
  }
  public var errorDescription: String? {
    if let preservedAt { return "保存时文件再次发生变化。请核对原文件和已保留的版本：\(preservedAt.path)" }
    return "磁盘版本已更改（\(file)），请另存为副本以保留当前修改。"
  }
}

public final class BundleStore {
  public let url: URL
  public private(set) var manifest: JSONValue
  public private(set) var originalDocument: JSONValue
  public private(set) var warning: String?
  public private(set) var recoveryNotice: String?
  var originals: [String: Data] = [:]
  let documentFile: String
  let markdownFile: String
  private var standalone: StandaloneMarkdown?
  public var isMarkdownFile: Bool { standalone != nil }
  public var savedMarkdownBytes: Data? { standalone?.bytes }
  public private(set) var savedMarkdownIdentity: String?
  public var searchMarkdownHash: String? { standalone.map { Self.hash($0.bytes) } }
  public var resourceRoot: URL { isMarkdownFile ? url.deletingLastPathComponent() : url }

  /// Compare the exact bytes used as the write precondition. A Markdown
  /// formatting-only change (including a BOM) can yield the same JSON.
  public func sameDiskGeneration(as other: BundleStore) -> Bool {
    url.path == other.url.path && originals == other.originals && savedMarkdownIdentity == other.savedMarkdownIdentity
      && standalone?.bytes == other.standalone?.bytes
  }

  public func comparisonText(for document: JSONValue) throws -> String {
    if let standalone { return try standalone.content(for: document) }
    return try Markdown.render(document, style: .literalSafe)
  }

  /// Comparison must never run journal recovery, legacy import or database
  /// repair. Refuse to adopt a partial sync or a different package at this URL.
  public func readOnlyDiskVersion() throws -> BundleStore {
    if isMarkdownFile { return try Self.openMarkdown(url) }
    let fm = FileManager.default
    let unavailable = BundleFailure("无法确认磁盘版本，请等待同步完成。")
    guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory
    else { throw unavailable }
    let journal = try Self.safeURL(".native-recovery", in: url)
    if fm.fileExists(atPath: journal.path), try !fm.contentsOfDirectory(atPath: journal.path).isEmpty {
      throw unavailable
    }
    guard let files = try OpenFiles(in: url) else { throw unavailable }
    let disk = try BundleStore(url: url, files: files)
    guard disk.warning == nil else { throw unavailable }
    if sameDiskGeneration(as: disk) { return disk }
    // Validate the identity, generation markers and both content hashes
    // against a second read. The first read also checked render support.
    guard try verifiedDiskVersion().sameDiskGeneration(as: disk) else { throw unavailable }
    return disk
  }

  public static func openMarkdown(_ url: URL) throws -> BundleStore {
    try StandaloneMarkdown.checkPath(url)
    let version = try StandaloneMarkdown.readVersion(url)
    let store = try BundleStore(markdown: url, bytes: version.bytes)
    store.savedMarkdownIdentity = version.identity
    return store
  }

  private init(markdown: URL, bytes: Data) throws {
    url = markdown.standardizedFileURL
    documentFile = ""
    markdownFile = markdown.lastPathComponent
    manifest = .object([:])
    originalDocument = try MarkdownImport.parse(StandaloneMarkdown.decode(bytes))
    standalone = try StandaloneMarkdown(bytes, document: originalDocument)
  }

  public func saveMarkdownAs(_ document: JSONValue, to target: URL, resources: AssetTree,
    replacing approved: BundleDestination?) throws -> BundleStore {
    guard let standalone else { throw BundleFailure("请选择 Markdown 文档。") }
    let expected = FileManager.default.fileExists(atPath: target.path) ? try StandaloneMarkdown.readVersion(target) : nil
    let observed = BundleDestination(path: target.standardizedFileURL.path, entries: expected.map { ["": Self.hash($0.bytes)] })
    guard approved == observed || (approved == nil && expected == nil) else {
      throw BundleFailure("目标已存在或发生变化，请重新选择并确认替换。")
    }
    let folder = target.deletingLastPathComponent()
    let selection = try resources.selecting(DocumentAssets.references(in: document.children, allowExternal: true))
    let pending = Set(selection.files.keys).union(selection.directories)
    let content = try standalone.rebased(standalone.content(for: document), from: resourceRoot, to: folder,
      pending: pending)
    let bytes = standalone.encoded(content)
    let copy = try BundleStore(markdown: target, bytes: bytes)
    copy.savedMarkdownIdentity = try StandaloneMarkdown.publish(bytes, at: target,
      expected: expected?.bytes, expectedIdentity: expected?.identity, resources: selection)
    return copy
  }

  public func importMarkdownCopy(_ document: JSONValue, to target: URL, resources: AssetTree) throws -> BundleStore {
    guard isMarkdownFile else { throw BundleFailure("请选择 Markdown 文档。") }
    let input = document == originalDocument ? nil : document
    return try LegacyImport.importDocument(from: url, to: target, markdownSnapshot: input,
      staged: resources)
  }

  public static func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  public static func safeURL(_ relative: String, in root: URL) throws -> URL {
    guard !relative.isEmpty, !relative.hasPrefix("/"),
      !relative.split(separator: "/").contains("..")
    else { throw BundleFailure("文件路径不合法：\(relative)") }
    // Directory enumeration may return /private/var while Foundation resolves
    // an existing root to /var but leaves a missing child under /private/var.
    // Normalize the root before constructing children so both use one alias.
    let root = root.standardizedFileURL
    let base = root.resolvingSymlinksInPath().standardizedFileURL
    let target = root.appendingPathComponent(relative).standardizedFileURL
    guard target.resolvingSymlinksInPath().path.hasPrefix(base.path + "/") else {
      throw BundleFailure("文件路径指向文档包外部：\(relative)")
    }
    // Content files cannot be symlinks, including links to another in-bundle file.
    var probe = target
    while probe.path != root.standardizedFileURL.path && probe.path != "/" {
      if (try? probe.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
        throw BundleFailure("暂不支持符号链接：\(relative)")
      }
      probe.deleteLastPathComponent()
    }
    return target
  }
  public static func openCompatible(
    _ url: URL, workspaceRoot: URL? = nil, legacyCacheDirectory: URL? = nil
  ) throws -> BundleStore {
    guard url.pathExtension.lowercased() == "kangaroo" else {
      if LegacyImport.requiresImport(url) { return try LegacyImport.importDocument(from: url) }
      return try BundleStore(url: url, workspaceRoot: workspaceRoot, legacyCacheDirectory: legacyCacheDirectory)
    }
    if let files = try loadFiles(url, workspaceRoot: workspaceRoot, legacyCacheDirectory: legacyCacheDirectory) {
      return try BundleStore(url: url, files: files)
    }
    return try LegacyImport.importDocument(from: url)
  }

  public convenience init(url: URL, workspaceRoot: URL? = nil, legacyCacheDirectory: URL? = nil) throws {
    guard let files = try Self.loadFiles(url, workspaceRoot: workspaceRoot, legacyCacheDirectory: legacyCacheDirectory) else {
      throw BundleFailure("此文档没有 document.json；请通过“打开”导入旧文档副本，原文件未修改。")
    }
    try self.init(url: url, files: files)
  }

  // Capture only the three authoritative files under the same read claim.
  // Parsing and rendering the rich document do not need to hold up other readers or writers.
  private struct OpenFiles {
    let manifest: JSONValue
    let manifestData: Data?
    let documentFile: String
    let markdownFile: String
    let document: Data
    let markdown: Data?
    var notice: String?

    init?(in root: URL) throws {
      let manifestURL = try BundleStore.safeURL("manifest.json", in: root)
      manifestData = try RecoveryTransaction.currentBytes(manifestURL)
      manifest = try manifestData.map { try JSONDecoder().decode(JSONValue.self, from: $0) } ?? .object([:])
      let json = manifest["document"]["file"].string, text = manifest["markdown"]["file"].string
      documentFile = json.isEmpty ? "document.json" : json
      markdownFile = text.isEmpty ? "text.md" : text
      let documentURL = try BundleStore.safeURL(documentFile, in: root)
      let markdownURL = try BundleStore.safeURL(markdownFile, in: root)
      guard Set([documentURL.path, markdownURL.path, manifestURL.path]).count == 3 else {
        throw BundleFailure("文档文件路径重复。")
      }
      guard let bytes = try RecoveryTransaction.currentBytes(documentURL) else { return nil }
      document = bytes
      markdown = try RecoveryTransaction.currentBytes(markdownURL)
    }
  }

  private static func loadFiles(_ url: URL, workspaceRoot: URL?, legacyCacheDirectory: URL?) throws -> OpenFiles? {
    var error: NSError?
    var result: Result<OpenFiles?, Error> = .failure(BundleFailure("无法协调读取文档。"))
    let coordinator = NSFileCoordinator()
    coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { root in
      result = Result {
        let journal = try safeURL(".native-recovery", in: root)
        // Successful saves leave the parent directory in place.
        if FileManager.default.fileExists(atPath: journal.path),
          try !FileManager.default.contentsOfDirectory(atPath: journal.path).isEmpty { return nil }
        return try OpenFiles(in: root)
      }
    }
    if let error { throw error }
    if let files = try result.get() { return files }

    // Never upgrade a live read claim. Recheck under exclusive access because
    // a different process may already have completed the transaction.
    coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &error) { root in
      result = Result {
        let recovered = try RecoveryTransaction.recover(in: root)
        let restored = try LegacyDatabase.restoreMissingDocument(
          in: root, workspaceRoot: workspaceRoot, cacheDirectory: legacyCacheDirectory)
        var files = try OpenFiles(in: root)
        if restored { files?.notice = "已从旧数据库恢复完整文档。" }
        else if recovered { files?.notice = "已恢复上次中断的保存。" }
        return files
      }
    }
    if let error { throw error }
    return try result.get()
  }

  private init(url: URL, files: OpenFiles) throws {
    self.url = url.standardizedFileURL
    manifest = files.manifest
    documentFile = files.documentFile
    markdownFile = files.markdownFile
    recoveryNotice = files.notice
    originalDocument = try JSONDecoder().decode(JSONValue.self, from: files.document)
    guard originalDocument.type == "doc", case .array = originalDocument["content"] else {
      throw BundleFailure("document.json 不是有效的富文档。")
    }
    originals[documentFile] = files.document
    originals["manifest.json"] = files.manifestData
    originals[markdownFile] = files.markdown
    for (key, filename) in [("document", documentFile), ("markdown", markdownFile)] {
      let expected = manifest[key]["sha256"].string
      if !expected.isEmpty && expected != Self.hash(originals[filename] ?? Data()) {
        warning = "检测到外部修改或未完成的保存（\(filename)），当前文档只读。请先在稳定版中处理冲突。"
      }
    }
    if manifest["formatVersion"].int > 2 { warning = "此文档由更新的文件格式创建，当前版本只读。" }
    if warning == nil {
      do { _ = try Markdown.render(originalDocument) } catch {
        warning = "当前文档包含尚未支持的节点或格式，已设为只读：" + error.localizedDescription
      }
    }
  }
  /// Copy the loaded baseline without rereading disk. A background writer owns
  /// this instance exclusively; the editor keeps its original store until the
  /// write completes. Reopening here would silently accept an external edit.
  public func detachedSaveCopy() -> BundleStore { BundleStore(copying: self) }
  /// Rebind an already opened snapshot after an exclusive filesystem move.
  public func relocated(to target: URL) -> BundleStore { BundleStore(copying: self, at: target) }
  private init(copying source: BundleStore, at target: URL? = nil) {
    url = target?.standardizedFileURL ?? source.url
    manifest = source.manifest
    standalone = source.standalone
    savedMarkdownIdentity = source.savedMarkdownIdentity
    originalDocument = source.originalDocument
    warning = source.warning
    recoveryNotice = source.recoveryNotice
    originals = source.originals
    documentFile = source.documentFile
    markdownFile = source.markdownFile
  }
  /// File writes follow the same commit marker contract as bundle-storage.js.
  /// No-op saves leave original bytes, projection and revision untouched.
  public func save(
    _ document: JSONValue, assets: [String: Data] = [:], directories: Set<String> = [],
    renaming: AttachmentRename? = nil, markdownStyle: Markdown.ProjectionStyle = .literalSafe, beforeWrite: ((Int) throws -> Void)? = nil,
    afterWrite: ((Int) throws -> Void)? = nil
  ) throws {
    // File coordination may fail before entering the writer if the item or
    // its parent was moved. Treat that like other external edits so the tab
    // offers a copy instead of repeatedly trying the missing location.
    if document != originalDocument || renaming != nil {
      let kind = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
      guard kind == (isMarkdownFile ? .typeRegular : .typeDirectory) else {
        throw BundleFileConflict(file: url.lastPathComponent)
      }
    }
    do {
      try saveOnce(document, assets: assets, directories: directories, renaming: renaming,
        markdownStyle: markdownStyle, beforeWrite: beforeWrite, afterWrite: afterWrite)
    } catch let conflict as BundleFileConflict {
      // Another editor can serialize identical JSON in a different key order.
      // Retry once only for a coherent, equivalent revision. The second write
      // still checks every source byte inside the normal coordinated transaction.
      guard !isMarkdownFile, renaming == nil, let fresh = try? verifiedDiskVersion(),
        Self.sameContent(fresh.originalDocument, originalDocument),
        fresh.originals[markdownFile] == originals[markdownFile],
        fresh.manifest["revision"].int >= manifest["revision"].int else { throw conflict }
      try fresh.saveOnce(document, assets: assets, directories: directories, renaming: nil,
        markdownStyle: markdownStyle, beforeWrite: beforeWrite, afterWrite: afterWrite)
      originals = fresh.originals
      originalDocument = fresh.originalDocument
      manifest = fresh.manifest
    }
  }

  // Tiptap omits the empty content array of a blank paragraph. No text,
  // marks, attributes or unknown fields are ignored by this comparison.
  private static func sameContent(_ lhs: JSONValue, _ rhs: JSONValue) -> Bool {
    if lhs == rhs { return true }
    func canonical(_ node: JSONValue) -> JSONValue {
      guard case .array(let children) = node["content"] else { return node }
      var fields = node.object
      if node.type == "paragraph", children.isEmpty { fields.removeValue(forKey: "content") }
      else { fields["content"] = .array(children.map(canonical)) }
      return .object(fields)
    }
    return canonical(lhs) == canonical(rhs)
  }

  /// Read a committed generation without running any recovery or writing to the
  /// source. Save As may use this generation as its verified attachment source.
  public func verifiedDiskVersion() throws -> BundleStore {
    guard !isMarkdownFile, warning == nil, !manifest["documentId"].string.isEmpty else {
      throw BundleFailure("无法确认原文档身份。")
    }
    let data = try Data(contentsOf: Self.safeURL("manifest.json", in: url))
    let disk = try JSONDecoder().decode(JSONValue.self, from: data)
    // A new native bundle declares its document format on the first edit.
    let firstCommit = manifest["revision"] == .number(0) && manifest["documentFormat"] == .null
      && disk["documentFormat"] == .string("tiptap-json")
    guard disk["documentId"] == manifest["documentId"], disk["format"] == manifest["format"],
      disk["formatVersion"] == manifest["formatVersion"], firstCommit || disk["documentFormat"] == manifest["documentFormat"],
      disk["document"]["file"].string == documentFile, disk["markdown"]["file"].string == markdownFile,
      disk["document"]["revision"] == disk["revision"], disk["markdown"]["generatedFromRevision"] == disk["revision"]
    else { throw BundleFailure("磁盘文档身份或版本已改变。") }
    let json = try Data(contentsOf: Self.safeURL(documentFile, in: url))
    let markdown = try Data(contentsOf: Self.safeURL(markdownFile, in: url))
    guard Self.hash(json) == disk["document"]["sha256"].string,
      Self.hash(markdown) == disk["markdown"]["sha256"].string
    else { throw BundleFailure("磁盘文档校验失败，请等待同步完成。") }
    let fresh = detachedSaveCopy()
    fresh.originalDocument = try JSONDecoder().decode(JSONValue.self, from: json)
    guard fresh.originalDocument.type == "doc", case .array = fresh.originalDocument["content"] else {
      throw BundleFailure("磁盘文档格式无效。")
    }
    fresh.manifest = disk
    fresh.originals = [documentFile: json, markdownFile: markdown, "manifest.json": data]
    return fresh
  }

  private func saveOnce(
    _ document: JSONValue, assets: [String: Data], directories: Set<String>,
    renaming: AttachmentRename?, markdownStyle: Markdown.ProjectionStyle,
    beforeWrite: ((Int) throws -> Void)?, afterWrite: ((Int) throws -> Void)?
  ) throws {
    guard document.type == "doc", case .array = document["content"] else {
      throw BundleFailure("无效的文档结构，无法保存。")
    }
    guard document != originalDocument || renaming != nil else { return }
    if let warning { throw BundleFailure(warning) }
    if let standalone {
      guard renaming == nil else { throw BundleFailure("请先将 Markdown 导入工作空间，再重命名附件。") }
      let bytes = try standalone.encoded(standalone.content(for: document))
      let updated = try StandaloneMarkdown(bytes, document: document)
      let tree = AssetTree(files: assets, directories: directories)
      let selection = try tree.selecting(DocumentAssets.references(in: document.children, allowExternal: true))
      if bytes != standalone.bytes || !selection.files.isEmpty || !selection.directories.isEmpty {
        savedMarkdownIdentity = try StandaloneMarkdown.publish(bytes, at: url, expected: standalone.bytes,
          expectedIdentity: savedMarkdownIdentity, resources: selection, beforeWrite: beforeWrite)
      }
      self.standalone = updated
      originalDocument = document
      return
    }
    let d = try document.encoded()
    let md = Data(try Markdown.render(document, style: markdownStyle).utf8)
    var next = manifest
    let revision = max(0, manifest["revision"].int) + 1
    next["format"] = .string("kangaroo")
    next["formatVersion"] = .number(2)
    next["documentFormat"] = .string("tiptap-json")
    next["revision"] = .number(Decimal(revision))
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    next["updatedAt"] = .string(formatter.string(from: Date()))
    if next["documentId"].string.isEmpty {
      next["documentId"] = .string(UUID().uuidString.lowercased())
    }
    next["document"]["file"] = .string(documentFile)
    next["document"]["sha256"] = .string(Self.hash(d))
    next["document"]["revision"] = .number(Decimal(revision))
    next["markdown"]["file"] = .string(markdownFile)
    next["markdown"]["sha256"] = .string(Self.hash(md))
    next["markdown"]["generatedFromRevision"] = .number(Decimal(revision))
    let references =
      assets.isEmpty && directories.isEmpty
      ? Set<String>() : try DocumentAssets.references(in: document.children)
    let selectedAssets = try AssetTree(files: assets, directories: directories).selecting(
      references)
    let mainFiles = [(documentFile, d), (markdownFile, md), ("manifest.json", try next.encoded())]
    if let renaming {
      guard assets.isEmpty, directories.isEmpty else { throw BundleFailure("请先保存新附件，再重命名。") }
      try renaming.validate(mainFiles: mainFiles.map(\.0))
    }
    var committedFiles = mainFiles
    var coordinationError: NSError?
    var result: Result<Void, Error> = .success(())
    NSFileCoordinator().coordinate(
      writingItemAt: url, options: .forMerging, error: &coordinationError
    ) { coordinated in
      result = Result {
        // Do not run another note's recovery journal if a sync operation has
        // moved or replaced the open package since its baseline was loaded.
        guard coordinated.standardizedFileURL.path == url.path,
          try RecoveryTransaction.currentBytes(Self.safeURL("manifest.json", in: url)) == originals["manifest.json"]
        else { throw BundleFileConflict(file: "manifest.json") }
        _ = try RecoveryTransaction.recover(in: url)
        for name in selectedAssets.directories where !name.hasPrefix("attachments/") {
          throw BundleFailure("新附件目录必须位于 attachments 目录：\(name)")
        }
        let directoryRecords = try DirectoryTransaction.prepare(
          selectedAssets.directories, root: url)
        var files: [(String, Data)] = []
        for name in selectedAssets.files.keys.sorted() {
          guard name.hasPrefix("attachments/"),
            try DocumentAssets.relativePath(DocumentAssets.encodedPath(name)) == name
          else {
            throw BundleFailure("新附件必须位于 attachments 目录。")
          }
          let target = try Self.safeURL(name, in: url)
          guard !mainFiles.contains(where: { (try? Self.safeURL($0.0, in: url)) == target }) else {
            throw BundleFailure("附件路径与文档文件重复。")
          }
          if let current = try RecoveryTransaction.currentBytes(target) {
            guard current == assets[name] else { throw BundleFileConflict(file: name) }
          } else {
            files.append((name, assets[name]!))
          }
        }
        files += mainFiles
        for (name, _) in files {
          let target = try Self.safeURL(name, in: url)
          let current = try RecoveryTransaction.currentBytes(target)
          guard current == originals[name] else {
            throw BundleFileConflict(file: name)
          }
        }
        if let renaming, try renaming.state(in: url) { throw BundleFailure("附件已经重命名，请重新打开。") }
        let recovery = try RecoveryTransaction.prepare(
          files: files, originals: originals, root: url, directories: directoryRecords,
          renaming: renaming)
        var written = [(String, Data)]()
        var created = [DirectoryTransaction]()
        var writeIndex = 0
        func verifyWritten(_ name: String, _ bytes: Data) throws {
          guard try RecoveryTransaction.currentBytes(Self.safeURL(name, in: url)) == bytes
          else { throw BundleFileConflict(file: name) }
        }
        do {
          if let renaming {
            try beforeWrite?(writeIndex)
            try renaming.apply(in: url)
            try afterWrite?(writeIndex)
            writeIndex += 1
          }
          for directory in directoryRecords {
            if directory.existed {
              guard try DirectoryTransaction.exists(Self.safeURL(directory.path, in: url)) else {
                throw BundleFailure("原附件目录已被移动：\(directory.path)")
              }
            } else {
              try beforeWrite?(writeIndex)
              try directory.create(in: url)
              created.append(directory)
              try afterWrite?(writeIndex)
              writeIndex += 1
            }
          }
          for file in files {
            try beforeWrite?(writeIndex)
            if let renaming, try !renaming.state(in: url) { throw BundleFailure("附件在保存时被移动。") }
            for directory in directoryRecords {
              guard try DirectoryTransaction.exists(Self.safeURL(directory.path, in: url)) else {
                throw BundleFailure("保存时附件目录被移动：\(directory.path)")
              }
            }
            try DirectoryTransaction.verifyNewContents(
              directoryRecords, filePaths: Set(files.map(\.0)), root: url)
            let (name, bytes) = file
            let target = try Self.safeURL(name, in: url)
            try Self.atomicWrite(bytes, to: target, creating: originals[name] == nil) {
              // An uncoordinated sync client can replace a file we already
              // wrote while the next file is being staged. Do not publish a
              // manifest for bytes we no longer have.
              if name == "manifest.json" {
                for (path, expected) in selectedAssets.files { try verifyWritten(path, expected) }
                for (path, expected) in mainFiles.dropLast() { try verifyWritten(path, expected) }
              }
              guard try RecoveryTransaction.currentBytes(Self.safeURL(name, in: url)) == originals[name]
              else { throw BundleFileConflict(file: name) }
            }
            written.append(file)
            try afterWrite?(writeIndex)
            writeIndex += 1
          }
          // Keep the recovery journal until the committed generation has
          // been verified, including changes during the final rename.
          for (name, bytes) in mainFiles { try verifyWritten(name, bytes) }
        } catch {
          // Restore in commit order; retain recovery files even if rollback fails.
          for (name, bytes) in written {
            let target = try Self.safeURL(name, in: url)
            let current = try RecoveryTransaction.currentBytes(target)
            if current == originals[name] { continue }
            guard current == bytes else { throw BundleFileConflict(file: name) }
            if let original = originals[name] {
              try Self.atomicWrite(original, to: target) { try verifyWritten(name, bytes) }
            } else {
              try FileManager.default.removeItem(at: target)
            }
          }
          for directory in created.reversed() { try directory.rollback(in: url) }
          if let renaming, try renaming.state(in: url) {
            try renaming.apply(in: url, reverse: true)
          }
          try? FileManager.default.removeItem(at: recovery)
          throw error
        }
        try? FileManager.default.removeItem(at: recovery)
        committedFiles = files
      }
    }
    if let coordinationError { throw coordinationError }
    try result.get()
    manifest = next
    originalDocument = document
    originals = Dictionary(uniqueKeysWithValues: committedFiles)
  }
  /// Workspace rename and duplication change metadata while retaining the exact
  /// rich document, Markdown projection and attachments from the source.
  public func updateWorkspaceMetadata(title: String? = nil, reseedIdentity: Bool = false, protectedAttachments: [JSONValue]? = nil) throws {
    guard !isMarkdownFile else { throw BundleFailure("Markdown 文件没有文档包元数据。") }
    if let warning { throw BundleFailure(warning) }
    var updated = manifest
    let now = ISO8601DateFormatter().string(from: Date())
    if reseedIdentity || updated["documentId"].string.isEmpty {
      updated["documentId"] = .string(UUID().uuidString.lowercased())
      updated["createdAt"] = .string(now)
    }
    if let title { updated["title"] = .string(title) }
    if let protectedAttachments { updated["protectedAttachments"] = .array(protectedAttachments) }
    let revision = reseedIdentity ? 1 : max(0, updated["revision"].int) + 1
    updated["updatedAt"] = .string(now)
    updated["revision"] = .number(Decimal(revision))
    updated["format"] = .string("kangaroo")
    updated["formatVersion"] = .number(2)
    updated["document"]["file"] = .string(documentFile)
    updated["document"]["sha256"] = .string(Self.hash(originals[documentFile] ?? Data()))
    updated["document"]["revision"] = .number(Decimal(revision))
    updated["markdown"]["file"] = .string(markdownFile)
    updated["markdown"]["sha256"] = .string(Self.hash(originals[markdownFile] ?? Data()))
    updated["markdown"]["generatedFromRevision"] = .number(Decimal(revision))
    let manifestBytes = try updated.encoded()
    var coordinationError: NSError?
    var result: Result<Void, Error> = .success(())
    NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) { _ in
      result = Result {
        for name in [documentFile, markdownFile, "manifest.json"] {
          guard try RecoveryTransaction.currentBytes(Self.safeURL(name, in: url)) == originals[name] else {
            throw BundleFailure("文档在文件操作期间被外部修改，请重新打开。")
          }
        }
        try Self.atomicWrite(manifestBytes, to: Self.safeURL("manifest.json", in: url))
      }
    }
    if let coordinationError { throw coordinationError }
    try result.get()
    manifest = updated
    originals["manifest.json"] = manifestBytes
  }
  static func atomicWrite(
    _ data: Data, to url: URL, creating: Bool = false, beforeReplace: () throws -> Void = {}
  ) throws {
    let folder = url.deletingLastPathComponent()
    let temp = folder.appendingPathComponent("." + UUID().uuidString + ".tmp")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    try data.write(to: temp, options: .withoutOverwriting)
    let handle = try FileHandle(forWritingTo: temp)
    try handle.synchronize()
    try handle.close()
    try beforeReplace()
    let result = creating
      ? renamex_np(temp.path, url.path, UInt32(RENAME_EXCL))
      : rename(temp.path, url.path)
    guard result == 0 else {
      if creating && errno == EEXIST { throw BundleFileConflict(file: url.lastPathComponent) }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    let fd = open(folder.path, O_RDONLY)
    if fd >= 0 {
      _ = fsync(fd)
      close(fd)
    }
  }
  public static func create(at url: URL) throws -> BundleStore {
    guard !FileManager.default.fileExists(atPath: url.path) else {
      throw BundleFailure("目标已存在，不能覆盖。")
    }
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    do {
      try FileManager.default.createDirectory(
        at: url.appendingPathComponent("attachments"), withIntermediateDirectories: true)
      try JSONValue.emptyDocument.encoded().write(
        to: url.appendingPathComponent("document.json"), options: .atomic)
      try Data("\n".utf8).write(to: url.appendingPathComponent("text.md"), options: .atomic)
      var m: JSONValue = .object([
        "documentId": .string(UUID().uuidString.lowercased()), "format": .string("kangaroo"),
        "formatVersion": .number(2), "revision": .number(0),
        "defaultLanguage": .string("markdown"), "rootBlockId": .string("root"),
        "createdAt": .string(ISO8601DateFormatter().string(from: Date())),
      ])
      m["document"] = .object([
        "file": .string("document.json"),
        "sha256": .string(hash(try Data(contentsOf: url.appendingPathComponent("document.json")))),
      ])
      m["markdown"] = .object([
        "file": .string("text.md"), "sha256": .string(hash(Data("\n".utf8))),
      ])
      try m.encoded().write(to: url.appendingPathComponent("manifest.json"), options: .atomic)
      return try BundleStore(url: url)
    } catch {
      try? FileManager.default.removeItem(at: url)
      throw error
    }
  }
}
