import Foundation

extension LegacyDatabase {
  /// Restore the bundle's authoritative files in place, as the existing app does.
  /// Keep the rich JSON and task identities intact; never parse its Markdown projection.
  @discardableResult
  public static func restoreIfNeeded(
    _ url: URL, workspaceRoot: URL? = nil, cacheDirectory: URL? = nil,
    checkpoint: ((String) throws -> Void)? = nil
  ) throws -> Bool {
    guard url.pathExtension.lowercased() == "kangaroo" else { return false }
    var coordinationError: NSError?
    var outcome: Result<Bool, Error> = .success(false)
    NSFileCoordinator().coordinate(
      writingItemAt: url, options: .forMerging, error: &coordinationError
    ) { coordinated in
      outcome = Result {
        _ = try RecoveryTransaction.recover(in: coordinated)
        return try restoreMissingDocument(in: coordinated, workspaceRoot: workspaceRoot,
          cacheDirectory: cacheDirectory, checkpoint: checkpoint)
      }
    }
    if let coordinationError { throw coordinationError }
    return try outcome.get()
  }

  /// The caller holds a coordinated write claim and has replayed the journal.
  static func restoreMissingDocument(
    in coordinated: URL, workspaceRoot: URL?, cacheDirectory: URL?,
    checkpoint: ((String) throws -> Void)? = nil
  ) throws -> Bool {
    guard coordinated.pathExtension.lowercased() == "kangaroo" else { return false }
    let manifestURL = try BundleStore.safeURL("manifest.json", in: coordinated)
    let manifestData = try RecoveryTransaction.currentBytes(manifestURL)
    var manifest =
      try manifestData.map { try JSONDecoder().decode(JSONValue.self, from: $0) }
      ?? .object([:])
    let documentName =
      manifest["document"]["file"].string.isEmpty
      ? "document.json" : manifest["document"]["file"].string
    let documentURL = try BundleStore.safeURL(documentName, in: coordinated)
    if FileManager.default.fileExists(atPath: documentURL.path) { return false }
    guard
      let record = try read(
        coordinated, workspaceRoot: workspaceRoot, cacheDirectory: cacheDirectory)
    else { return false }
    guard max(manifest["formatVersion"].int, record.manifest["formatVersion"].int) <= 2 else {
      throw BundleFailure("旧数据库或文档清单使用了较新的格式，未自动迁移。")
    }
    let markdownName: String
    if !manifest["markdown"]["file"].string.isEmpty {
      markdownName = manifest["markdown"]["file"].string
    } else if FileManager.default.fileExists(
      atPath: coordinated.appendingPathComponent("text.md").path)
    {
      markdownName = "text.md"
    } else if FileManager.default.fileExists(
      atPath: coordinated.appendingPathComponent("text.markdown").path)
    {
      markdownName = "text.markdown"
    } else {
      markdownName = "text.md"
    }
    let markdownURL = try BundleStore.safeURL(markdownName, in: coordinated)
    guard Set([documentURL.path, markdownURL.path, manifestURL.path]).count == 3,
      ![documentURL, markdownURL].contains(where: {
        let journal = coordinated.standardizedFileURL.appendingPathComponent(".native-recovery").path
        return $0.path == journal || $0.path.hasPrefix(journal + "/")
      })
    else { throw BundleFailure("旧文档清单的文件路径重复或无效。") }
    let markdownData = try RecoveryTransaction.currentBytes(markdownURL)
    let expectedMarkdown = manifest["markdown"]["sha256"].string
    if !expectedMarkdown.isEmpty, let markdownData,
      BundleStore.hash(markdownData) != expectedMarkdown
    {
      throw BundleFailure("Markdown 已被外部修改，不能静默恢复数据库中的另一个版本。原文件和数据库均已保留。")
    }
    let documentData = try record.document.encoded()
    try validateMissingDocument(record, manifest: manifest)
    let projection = markdownData ?? Data(((try? Markdown.render(record.document)) ?? "").utf8)
    let timestamp = ISO8601DateFormatter().string(from: Date())
    manifest = .object(
      record.manifest.object.merging(manifest.object) { _, original in original })
    if !record.manifest["documentId"].string.isEmpty {
      manifest["documentId"] = record.manifest["documentId"]
    }
    if manifest["documentId"].string.isEmpty {
      manifest["documentId"] = .string(UUID().uuidString.lowercased())
    }
    if !record.manifest["title"].string.isEmpty { manifest["title"] = record.manifest["title"] }
    if manifest["title"].string.isEmpty {
      manifest["title"] = .string(coordinated.deletingPathExtension().lastPathComponent)
    }
    if manifest["createdAt"].string.isEmpty { manifest["createdAt"] = .string(timestamp) }
    let revision = max(0, manifest["revision"].int) + 1
    manifest["format"] = .string("kangaroo")
    manifest["formatVersion"] = .number(2)
    manifest["documentFormat"] = .string("tiptap-json")
    manifest["revision"] = .number(Decimal(revision))
    manifest["updatedAt"] = .string(timestamp)
    manifest["document"]["file"] = .string(documentName)
    manifest["document"]["sha256"] = .string(BundleStore.hash(documentData))
    manifest["document"]["revision"] = .number(Decimal(revision))
    manifest["markdown"]["file"] = .string(markdownName)
    manifest["markdown"]["sha256"] = .string(BundleStore.hash(projection))
    manifest["markdown"]["generatedFromRevision"] = .number(Decimal(revision))
    manifest["nativeLegacyRestore"] = .object([
      "databasePath": .string(record.database.path), "restoredAt": .string(timestamp),
      "contentSignature": record.contentRow["content_signature"],
    ])
    let files = [
      (documentName, documentData), (markdownName, projection),
      ("manifest.json", try manifest.encoded()),
    ]
    var originals: [String: Data] = [:]
    originals[markdownName] = markdownData
    originals["manifest.json"] = manifestData
    func verifyFiles() throws {
      for (name, _) in files {
        guard
          try RecoveryTransaction.currentBytes(BundleStore.safeURL(name, in: coordinated))
            == originals[name]
        else { throw BundleFailure("恢复前文档文件已变化：\(name)。未覆盖外部修改。") }
      }
    }
    func verifyDatabase() throws {
      guard
        try read(coordinated, workspaceRoot: workspaceRoot, cacheDirectory: cacheDirectory)
          == record
      else { throw BundleFailure("恢复期间旧数据库中的文档发生变化，已停止恢复。") }
    }
    try checkpoint?("snapshot")
    try verifyFiles()
    try verifyDatabase()
    let recovery = try RecoveryTransaction.prepare(
      files: files, originals: originals, root: coordinated)
    var written: [(String, Data)] = []
    do {
      try checkpoint?("prepared")
      for (name, data) in files {
        try verifyDatabase()
        let target = try BundleStore.safeURL(name, in: coordinated)
        guard try RecoveryTransaction.currentBytes(target) == originals[name] else {
          throw BundleFailure("恢复期间文件已被修改：\(name)")
        }
        if data != originals[name] {
          try BundleStore.atomicWrite(data, to: target)
          written.append((name, data))
        }
        try checkpoint?("write:" + name)
      }
      try verifyDatabase()
    } catch {
      for (name, data) in written {
        let target = try BundleStore.safeURL(name, in: coordinated)
        guard try RecoveryTransaction.currentBytes(target) == data else {
          throw BundleFailure("恢复回滚时发现外部修改，已保留恢复记录：\(name)")
        }
        if let original = originals[name] {
          try BundleStore.atomicWrite(original, to: target)
        } else {
          try FileManager.default.removeItem(at: target)
        }
      }
      try? FileManager.default.removeItem(at: recovery)
      throw error
    }
    try? FileManager.default.removeItem(at: recovery)
    return true
  }

  /// A modern manifest can describe a newer revision than the legacy index.
  /// Only restore a declared missing revision when its bytes can be identified.
  static func validateMissingDocument(_ record: Record, manifest: JSONValue) throws {
    let expected = manifest["document"]["sha256"].string
    guard !expected.isEmpty else { return }
    let raw = record.contentRow["document_json"].string
    let candidates = [Data(raw.utf8), Data((raw + "\n").utf8), try record.document.encoded()]
    guard candidates.contains(where: { BundleStore.hash($0) == expected }) else {
      throw BundleFailure("缺失正文的清单校验值与旧数据库不一致，无法确认是同一版本。未恢复或覆盖任何文件。")
    }
  }
}
