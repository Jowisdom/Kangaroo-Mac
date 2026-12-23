import Darwin
import Foundation
import NativeSQLite

/// Compatibility with the former DB-first format. No database is created,
/// upgraded, checkpointed, quarantined or modified by this reader.
public enum LegacyDatabase {
  public struct Record: Equatable {
    public let database: URL
    public let document: JSONValue
    public let contentRow: JSONValue
    public let metadataRow: JSONValue
    public var manifest: JSONValue {
      var value: JSONValue = .object([:])
      for (column, key) in [
        ("document_id", "documentId"), ("document_title", "title"), ("format", "format"),
        ("format_version", "formatVersion"), ("app_version", "appVersion"),
        ("created_at", "createdAt"),
        ("default_language", "defaultLanguage"), ("root_block_id", "rootBlockId"),
        ("document_format", "documentFormat"),
      ] where metadataRow[column] != .null { value[key] = metadataRow[column] }
      return value
    }
  }
  public static var defaultCacheDirectory: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Application Support/Kangaroo/workspace-indexes")
  }
  public static func cacheDatabase(for root: URL, cacheDirectory: URL? = nil) -> URL {
    let key = BundleStore.hash(Data(root.standardizedFileURL.path.utf8)).prefix(32)
    return (cacheDirectory ?? defaultCacheDirectory).appendingPathComponent(String(key))
      .appendingPathComponent("index.sqlite")
  }
  private static func candidates(for bundle: URL, workspaceRoot: URL?, cacheDirectory: URL?) throws
    -> [URL]
  {
    let path = bundle.standardizedFileURL
    var roots: [URL] = []
    if let workspaceRoot {
      let root = workspaceRoot.standardizedFileURL
      guard path.path.hasPrefix(root.path + "/") else { return [] }
      roots = [root]
    } else {
      var ancestor = path.deletingLastPathComponent()
      while ancestor.path != "/" {
        roots.append(ancestor)
        ancestor.deleteLastPathComponent()
      }
    }
    func exists(_ url: URL) throws -> Bool {
      do {
        _ = try FileManager.default.attributesOfItem(atPath: url.path)
        return true
      } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return false }
    }
    return try roots.compactMap { root in
      let cached = cacheDatabase(for: root, cacheDirectory: cacheDirectory)
      if try exists(cached) { return cached }
      // The original app never imports a second stale legacy DB after this marker.
      if try exists(cached.deletingLastPathComponent().appendingPathComponent(".legacy-imported")) {
        return nil
      }
      let legacy = root.appendingPathComponent(".kangaroo-todos.sqlite")
      return try exists(legacy) ? legacy : nil
    }
  }
  public static func read(_ bundle: URL, workspaceRoot: URL? = nil, cacheDirectory: URL? = nil)
    throws -> Record?
  {
    var found: Record?
    for candidate in try candidates(
      for: bundle, workspaceRoot: workspaceRoot, cacheDirectory: cacheDirectory)
    {
      if let record = try readDatabase(candidate, bundle: bundle.standardizedFileURL) {
        if let found, found.document != record.document {
          throw BundleFailure("多个工作空间数据库保存了不同版本的此文档，请从对应工作空间打开。未修改任何数据。")
        }
        if found == nil { found = record }
      }
    }
    return found
  }
  private static func readDatabase(_ url: URL, bundle: URL) throws -> Record? {
    let connection = try Connection(url)
    try connection.execute("PRAGMA query_only = ON")
    try connection.execute("PRAGMA trusted_schema = OFF")
    try connection.execute("BEGIN")
    defer { try? connection.execute("ROLLBACK") }
    guard try connection.hasTable("document_content") else { return nil }
    var rows = try connection.query(
      "SELECT * FROM document_content WHERE bundle_path = ? LIMIT 2", bindings: [bundle.path])
    var relocation: JSONValue?
    if rows.isEmpty {
      // A copied workspace can carry a database whose bundle_path values still
      // refer to the original volume. Never identify a document by its filename.
      guard let data = try RecoveryTransaction.currentBytes(BundleStore.safeURL("manifest.json", in: bundle)),
        let manifest = try? JSONDecoder().decode(JSONValue.self, from: data),
        !manifest["documentId"].string.isEmpty, !manifest["document"]["sha256"].string.isEmpty,
        try connection.hasTable("document_meta") else { return nil }
      rows = try connection.query("""
        SELECT content.* FROM document_content AS content
        JOIN document_meta AS meta ON content.bundle_path = meta.bundle_path
        WHERE meta.document_id = ? LIMIT 2
        """, bindings: [manifest["documentId"].string])
      relocation = manifest
    }
    guard let row = rows.first else { return nil }
    guard rows.count == 1 else { throw BundleFailure("旧数据库中存在重复文档记录，未选择任意版本。") }
    guard case .string(let json) = row["document_json"], let data = json.data(using: .utf8) else {
      throw BundleFailure("旧数据库的富文档内容不是有效文本。")
    }
    let document: JSONValue
    do { document = try JSONDecoder().decode(JSONValue.self, from: data) } catch {
      throw BundleFailure("旧数据库中的富文档 JSON 损坏；未用 Markdown 覆盖。")
    }
    guard document.type == "doc", case .array = document["content"] else {
      throw BundleFailure("旧数据库中的富文档结构无效。")
    }
    let metadata: JSONValue
    if try connection.hasTable("document_meta") {
      metadata =
        try connection.query(
          "SELECT * FROM document_meta WHERE bundle_path = ? LIMIT 1", bindings: [row["bundle_path"].string]
        ).first ?? .object([:])
    } else {
      metadata = .object([:])
    }
    let record = Record(database: url, document: document, contentRow: row, metadataRow: metadata)
    if let relocation {
      guard record.manifest["documentId"] == relocation["documentId"] else {
        throw BundleFailure("旧数据库的文档身份不一致，无法定位原文档。")
      }
      try validateMissingDocument(record, manifest: relocation)
    }
    return record
  }
  /// Reads a workspace search snapshot without restoring or otherwise writing the bundle.
  public static func readBundle(_ url: URL, workspaceRoot: URL? = nil, cacheDirectory: URL? = nil)
    throws -> (document: JSONValue, manifest: JSONValue)
  {
    let result = try readSnapshot(url, workspaceRoot: workspaceRoot, cacheDirectory: cacheDirectory, allowMarkdown: false)
    return (result.document, result.manifest)
  }

  public struct Snapshot {
    public let document: JSONValue
    public let manifest: JSONValue
    public let markdownHash: String?
    public let documentHash: String?
  }

  public static func readSnapshot(_ url: URL, workspaceRoot: URL?, cacheDirectory: URL?, allowMarkdown: Bool,
    beforeSearchRead: ((URL) -> Void)? = nil)
    throws -> Snapshot
  {
    let manifestURL = try BundleStore.safeURL("manifest.json", in: url)
    let bytes = try RecoveryTransaction.currentBytes(manifestURL)
    let manifest =
      try bytes.map { try JSONDecoder().decode(JSONValue.self, from: $0) } ?? .object([:])
    let file = manifest["document"]["file"].string
    let documentURL = try BundleStore.safeURL(file.isEmpty ? "document.json" : file, in: url)
    beforeSearchRead?(documentURL)
    if let data = try RecoveryTransaction.currentBytes(documentURL) {
      let document = try JSONDecoder().decode(JSONValue.self, from: data)
      guard document.type == "doc", case .array = document["content"] else {
        throw BundleFailure("富文档结构无效。")
      }
      return Snapshot(document: document, manifest: manifest, markdownHash: nil,
        documentHash: allowMarkdown ? BundleStore.hash(data) : nil)
    }
    guard let record = try read(url, workspaceRoot: workspaceRoot, cacheDirectory: cacheDirectory)
    else {
      // This fallback is for search only. Never overwrite a missing rich document
      // with a projection, or mask a broken database, unsafe path or newer format.
      guard allowMarkdown, manifest["formatVersion"].int <= 2,
        manifest["document"]["sha256"].string.isEmpty else {
        throw BundleFailure("未找到富文档文件或旧数据库记录。")
      }
      let name = manifest["markdown"]["file"].string
      for relative in name.isEmpty ? ["text.md", "text.markdown"] : [name] {
        guard let data = try RecoveryTransaction.currentBytes(BundleStore.safeURL(relative, in: url)) else { continue }
        let hash = BundleStore.hash(data), expected = manifest["markdown"]["sha256"].string
        guard (expected.isEmpty || expected == hash), let source = String(data: data, encoding: .utf8)
        else { throw BundleFailure("Markdown 编码或校验值无效。") }
        return Snapshot(document: try MarkdownImport.parse(source), manifest: manifest, markdownHash: hash, documentHash: nil)
      }
      throw BundleFailure("未找到可搜索的正文。")
    }
    try validateMissingDocument(record, manifest: manifest)
    return Snapshot(document: record.document,
      manifest: .object(record.manifest.object.merging(manifest.object) { _, existing in existing }),
      markdownHash: nil, documentHash: allowMarkdown ? BundleStore.hash(try record.document.encoded()) : nil)
  }

  private final class Connection {
    var db: OpaquePointer?
    let url: URL
    init(_ url: URL) throws {
      self.url = url
      guard
        try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]).isSymbolicLink
          != true
      else { throw BundleFailure("旧数据库是符号链接，无法安全读取。") }
      // Foundation canonicalizes /private/var back to /var; SQLite NOFOLLOW
      // rejects that macOS system alias. Keep realpath's physical C path.
      guard let physicalPath = realpath(url.path, nil) else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      defer { free(physicalPath) }
      let result = sqlite3_open_v2(
        physicalPath, &db,
        SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_PRIVATECACHE
          | SQLITE_OPEN_NOFOLLOW, nil)
      guard result == SQLITE_OK, sqlite3_db_readonly(db, "main") == 1 else {
        let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开"
        if let db {
          sqlite3_close(db)
          self.db = nil
        }
        throw BundleFailure("无法只读打开旧数据库：\(message)")
      }
      sqlite3_busy_timeout(db, 1500)
      sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 128 * 1024 * 1024)
    }
    deinit { if let db { sqlite3_close(db) } }
    func execute(_ sql: String) throws { _ = try query(sql) }
    func hasTable(_ name: String) throws -> Bool {
      !(try query(
        "SELECT name FROM sqlite_schema WHERE type = 'table' AND name = ?", bindings: [name]))
        .isEmpty
    }
    func query(_ sql: String, bindings: [String] = []) throws -> [JSONValue] {
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
      defer { sqlite3_finalize(statement) }
      for (index, value) in bindings.enumerated() {
        let status = value.withCString {
          sqlite3_bind_text(
            statement, Int32(index + 1), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)
          )
        }
        guard status == SQLITE_OK else { throw failure() }
      }
      var output: [JSONValue] = []
      while true {
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return output }
        guard status == SQLITE_ROW else { throw failure() }
        var row: [String: JSONValue] = [:]
        for index in 0..<sqlite3_column_count(statement) {
          let name = String(cString: sqlite3_column_name(statement, index))
          switch sqlite3_column_type(statement, index) {
          case SQLITE_INTEGER: row[name] = .number(Decimal(sqlite3_column_int64(statement, index)))
          case SQLITE_FLOAT: row[name] = .number(Decimal(sqlite3_column_double(statement, index)))
          case SQLITE_NULL: row[name] = .null
          default:
            guard let pointer = sqlite3_column_text(statement, index) else {
              row[name] = .string("")
              continue
            }
            let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, index)))
            guard let text = String(data: data, encoding: .utf8) else {
              throw BundleFailure("旧数据库包含无效的 UTF-8 字段。")
            }
            row[name] = .string(text)
          }
        }
        output.append(.object(row))
      }
    }
    func failure() -> BundleFailure {
      BundleFailure("旧数据库读取失败：\(String(cString: sqlite3_errmsg(db)))。数据库和文档均未修改。")
    }
  }
}
