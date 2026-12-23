import Foundation
import KangarooCore
import NativeSQLite

final class LegacySQLFixture {
  let url: URL
  var db: OpaquePointer?
  init(_ url: URL) throws {
    self.url = url
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard
      sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK
    else { throw BundleFailure("fixture database open") }
    try run(
      "CREATE TABLE IF NOT EXISTS document_content (bundle_path TEXT PRIMARY KEY, root_path TEXT, relative_path TEXT, document_json TEXT, content_signature TEXT, indexed_at INTEGER, updated_at INTEGER)"
    )
    try run(
      "CREATE TABLE IF NOT EXISTS document_meta (bundle_path TEXT PRIMARY KEY, document_title TEXT, document_id TEXT, format TEXT, format_version INTEGER, created_at TEXT, app_version TEXT, default_language TEXT, root_block_id TEXT, document_format TEXT)"
    )
  }
  deinit { sqlite3_close(db) }
  func run(_ sql: String, _ values: [String] = []) throws {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
      throw BundleFailure(String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_finalize(statement) }
    for (i, value) in values.enumerated() {
      _ = value.withCString {
        sqlite3_bind_text(
          statement, Int32(i + 1), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
      }
    }
    var result = sqlite3_step(statement)
    while result == SQLITE_ROW { result = sqlite3_step(statement) }
    guard result == SQLITE_DONE else { throw BundleFailure(String(cString: sqlite3_errmsg(db))) }
  }
  func insert(_ document: JSONValue, at bundle: URL, root: URL) throws {
    try run(
      "INSERT OR REPLACE INTO document_content VALUES (?, ?, ?, ?, 'fixture-signature', 10, 20)",
      [
        bundle.path, root.path, String(bundle.path.dropFirst(root.path.count + 1)),
        String(decoding: document.encoded(), as: UTF8.self),
      ])
    try run(
      "INSERT OR REPLACE INTO document_meta VALUES (?, '数据库标题', 'legacy-document-id', 'kangaroo', 1, '2020-01-01T00:00:00Z', '1.0.0', 'markdown', 'root', 'tiptap-json')",
      [bundle.path])
  }
}

extension BundleStoreTests {
  func legacyDocument() -> JSONValue {
    .object([
      "type": .string("doc"), "futureRoot": .bool(true),
      "content": .array([
        .object([
          "type": .string("heading"), "attrs": .object(["level": .number(2)]),
          "content": .array([.text("旧版数据库 中文 👩🏽‍💻")]),
        ]),
        .object([
          "type": .string("taskList"),
          "content": .array([
            .object([
              "type": .string("taskItem"),
              "attrs": .object([
                "id": .string("legacy-task"), "checked": .bool(true), "headingLevel": .number(3),
                "calendar": .object([
                  "startDate": .string("2026-12-01"), "futureCalendar": .number(7),
                ]), "completedAt": .string("2026-12-01T01:00:00Z"),
              ]), "content": .array([.paragraph("重庆银行安排")]),
            ])
          ]),
        ]),
        .object([
          "type": .string("kangarooAttachment"),
          "attrs": .object([
            "href": .string("attachments/report.bin"), "label": .string("原有附件"),
            "id": .string("legacy-asset"),
          ]),
        ]),
      ]),
    ])
  }
  func legacyBundle(_ name: String = "旧文档.kangaroo") throws -> URL {
    let bundle = root.appendingPathComponent(name)
    try FileManager.default.createDirectory(
      at: bundle.appendingPathComponent("attachments"), withIntermediateDirectories: true)
    try Data([0, 1, 255]).write(to: bundle.appendingPathComponent("attachments/report.bin"))
    try Data("# Original lossy projection\n".utf8).write(
      to: bundle.appendingPathComponent("text.md"))
    return bundle
  }
  func testLegacyDatabaseRelocationRequiresUniqueIdentityAndDigest() throws {
    let bundle = try legacyBundle("新路径.kangaroo"), document = legacyDocument()
    let db = try LegacySQLFixture(root.appendingPathComponent(".kangaroo-todos.sqlite"))
    let old = root.appendingPathComponent("旧路径.kangaroo")
    try db.insert(document, at: old, root: root)
    let manifestURL = bundle.appendingPathComponent("manifest.json")
    var manifest: JSONValue = .object(["documentId": .string("legacy-document-id")])
    try manifest.encoded().write(to: manifestURL)
    XCTAssertNil(try LegacyDatabase.read(bundle, workspaceRoot: root))
    manifest["document"] = .object(["sha256": .string("unverified")])
    try manifest.encoded().write(to: manifestURL)
    XCTAssertThrowsError(try LegacyDatabase.restoreIfNeeded(bundle, workspaceRoot: root))
    manifest["document"]["sha256"] = .string(BundleStore.hash(try document.encoded()))
    try manifest.encoded().write(to: manifestURL)
    try db.insert(document, at: root.appendingPathComponent("重复.kangaroo"), root: root)
    XCTAssertThrowsError(try LegacyDatabase.restoreIfNeeded(bundle, workspaceRoot: root))
    XCTAssertEqual(FileManager.default.fileExists(atPath: bundle.appendingPathComponent("document.json").path), false)
    try db.run("DELETE FROM document_meta WHERE bundle_path <> ?", [old.path])
    let before = try Data(contentsOf: db.url)
    XCTAssertEqual(try LegacyDatabase.readBundle(bundle, workspaceRoot: root).document, document)
    XCTAssertEqual(try BundleStore(url: bundle, workspaceRoot: root).originalDocument, document)
    XCTAssertEqual(try Data(contentsOf: db.url), before)
  }

  func testLegacyDatabaseRestoresRichDocumentWithoutTouchingDatabase() throws {
    let bundle = try legacyBundle("资料/旧文档.kangaroo")
    let document = legacyDocument()
    let db = try LegacySQLFixture(root.appendingPathComponent(".kangaroo-todos.sqlite"))
    try db.insert(document, at: bundle, root: root)
    let before = try Data(contentsOf: db.url)
    let markdown = try Data(contentsOf: bundle.appendingPathComponent("text.md"))
    let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey])!
    let enumerated = enumerator.allObjects.compactMap { $0 as? URL }.first { $0.pathExtension == "kangaroo" }!
    let snapshot = try LegacyDatabase.readBundle(enumerated, workspaceRoot: root)
    XCTAssertEqual(snapshot.document, document)
    XCTAssertEqual(snapshot.manifest["documentId"].string, "legacy-document-id")
    XCTAssertEqual(
      FileManager.default.fileExists(atPath: bundle.appendingPathComponent("document.json").path),
      false)
    let store = try BundleStore.openCompatible(bundle, workspaceRoot: root)
    XCTAssertEqual(store.url.path, bundle.standardizedFileURL.path)
    XCTAssertEqual(store.originalDocument, document)
    XCTAssertEqual(store.manifest["documentId"].string, "legacy-document-id")
    XCTAssertEqual(store.manifest["title"].string, "数据库标题")
    XCTAssertEqual(store.manifest["createdAt"].string, "2020-01-01T00:00:00Z")
    XCTAssertNil(store.warning)
    XCTAssertEqual(store.recoveryNotice?.contains("旧数据库"), true)
    XCTAssertEqual(try Data(contentsOf: db.url), before)
    XCTAssertEqual(try Data(contentsOf: bundle.appendingPathComponent("text.md")), markdown)
    XCTAssertEqual(
      try Data(contentsOf: bundle.appendingPathComponent("attachments/report.bin")),
      Data([0, 1, 255]))
    let filesBefore = try files(bundle)
    _ = try BundleStore(url: bundle)
    XCTAssertEqual(try files(bundle), filesBefore)
    var edited = document
    edited["content"] = .array(document.children + [.paragraph("原生编辑")])
    try store.save(edited)
    XCTAssertEqual(try BundleStore(url: bundle).originalDocument, edited)
    XCTAssertEqual(try Data(contentsOf: db.url), before)
  }
  func testLegacyDatabaseCachePriorityAndImportMarker() throws {
    let bundle = try legacyBundle()
    let legacy = try LegacySQLFixture(root.appendingPathComponent(".kangaroo-todos.sqlite"))
    try legacy.insert(legacyDocument(), at: bundle, root: root)
    let cache = root.appendingPathComponent("cache")
    let cached = try LegacySQLFixture(
      LegacyDatabase.cacheDatabase(for: root, cacheDirectory: cache))
    var newer = legacyDocument()
    newer["content"] = .array(newer.children + [.paragraph("cache newer")])
    try cached.insert(newer, at: bundle, root: root)
    XCTAssertEqual(
      try LegacyDatabase.read(bundle, workspaceRoot: root, cacheDirectory: cache)?.document, newer)
    try cached.run("DELETE FROM document_content")
    XCTAssertNil(try LegacyDatabase.read(bundle, workspaceRoot: root, cacheDirectory: cache))
    let alternative = root.appendingPathComponent("empty-cache")
    let marker = LegacyDatabase.cacheDatabase(for: root, cacheDirectory: alternative)
      .deletingLastPathComponent().appendingPathComponent(".legacy-imported")
    try FileManager.default.createDirectory(
      at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("already migrated".utf8).write(to: marker)
    XCTAssertNil(try LegacyDatabase.read(bundle, workspaceRoot: root, cacheDirectory: alternative))
    let other = try legacyBundle("other.kangaroo")
    XCTAssertNil(try LegacyDatabase.read(other, workspaceRoot: root, cacheDirectory: cache))
  }
  func testLegacyDatabaseReadsUncheckpointedWAL() throws {
    let bundle = try legacyBundle()
    let db = try LegacySQLFixture(root.appendingPathComponent(".kangaroo-todos.sqlite"))
    try db.run("PRAGMA journal_mode=WAL")
    try db.run("PRAGMA wal_autocheckpoint=0")
    try db.insert(legacyDocument(), at: bundle, root: root)
    try db.run("PRAGMA wal_checkpoint(TRUNCATE)")
    var newest = legacyDocument()
    newest["content"] = .array(newest.children + [.paragraph("WAL 最新内容")])
    try db.insert(newest, at: bundle, root: root)
    let wal = URL(fileURLWithPath: db.url.path + "-wal")
    let before = try Data(contentsOf: db.url)
    let beforeWAL = try Data(contentsOf: wal)
    XCTAssertEqual(beforeWAL.isEmpty, false)
    XCTAssertEqual(try LegacyDatabase.read(bundle, workspaceRoot: root)?.document, newest)
    let store = try BundleStore(url: bundle, workspaceRoot: root)
    XCTAssertEqual(store.originalDocument, newest)
    XCTAssertEqual(try Data(contentsOf: db.url), before)
    XCTAssertEqual(try Data(contentsOf: wal), beforeWAL)
  }
  func testLegacyDatabaseNeverMasksCorruptRichFilesOrRows() throws {
    let bundle = try legacyBundle()
    let db = try LegacySQLFixture(root.appendingPathComponent(".kangaroo-todos.sqlite"))
    try db.insert(legacyDocument(), at: bundle, root: root)
    let json = bundle.appendingPathComponent("document.json")
    try Data("broken".utf8).write(to: json)
    XCTAssertThrowsError(try BundleStore.openCompatible(bundle, workspaceRoot: root))
    XCTAssertEqual(try String(contentsOf: json, encoding: .utf8), "broken")
    try FileManager.default.removeItem(at: json)
    try db.run("UPDATE document_content SET document_json='broken'")
    XCTAssertThrowsError(try LegacyDatabase.restoreIfNeeded(bundle, workspaceRoot: root))
    XCTAssertEqual(FileManager.default.fileExists(atPath: json.path), false)
    try db.insert(legacyDocument(), at: bundle, root: root)
    try db.run("UPDATE document_meta SET format_version=99")
    XCTAssertThrowsError(try LegacyDatabase.restoreIfNeeded(bundle, workspaceRoot: root))
    XCTAssertEqual(FileManager.default.fileExists(atPath: json.path), false)
    // Modern rich files remain authoritative even with an invalid old database.
    try legacyDocument().encoded().write(to: json)
    XCTAssertEqual(
      try BundleStore(url: bundle, workspaceRoot: root).originalDocument, legacyDocument())
  }
  func testLegacyDatabaseRestoreRollsBackEveryFailure() throws {
    let bundle = try legacyBundle()
    let db = try LegacySQLFixture(root.appendingPathComponent(".kangaroo-todos.sqlite"))
    try db.insert(legacyDocument(), at: bundle, root: root)
    let projection = try Data(contentsOf: bundle.appendingPathComponent("text.md"))
    let database = try Data(contentsOf: db.url)
    for point in [
      "snapshot", "prepared", "write:document.json", "write:text.md", "write:manifest.json",
    ] {
      XCTAssertThrowsError(
        try LegacyDatabase.restoreIfNeeded(
          bundle, workspaceRoot: root,
          checkpoint: { if $0 == point { throw BundleFailure("injected") } }))
      XCTAssertEqual(
        FileManager.default.fileExists(atPath: bundle.appendingPathComponent("document.json").path),
        false)
      XCTAssertEqual(
        FileManager.default.fileExists(atPath: bundle.appendingPathComponent("manifest.json").path),
        false)
      XCTAssertEqual(try Data(contentsOf: bundle.appendingPathComponent("text.md")), projection)
      XCTAssertEqual(try Data(contentsOf: db.url), database)
    }
    XCTAssertNil(try BundleStore(url: bundle, workspaceRoot: root).warning)
  }
  func testLegacyDatabaseDetectsConcurrentDatabaseAndFileChanges() throws {
    let bundle = try legacyBundle()
    let db = try LegacySQLFixture(root.appendingPathComponent(".kangaroo-todos.sqlite"))
    let document = legacyDocument()
    try db.insert(document, at: bundle, root: root)
    var changed = document
    changed["content"] = .array(document.children + [.paragraph("并发修改")])
    XCTAssertThrowsError(
      try LegacyDatabase.restoreIfNeeded(
        bundle, workspaceRoot: root,
        checkpoint: {
          if $0 == "write:document.json" { try db.insert(changed, at: bundle, root: self.root) }
        }))
    XCTAssertEqual(
      FileManager.default.fileExists(atPath: bundle.appendingPathComponent("document.json").path),
      false)
    XCTAssertEqual(try LegacyDatabase.read(bundle, workspaceRoot: root)?.document, changed)
    let json = bundle.appendingPathComponent("document.json")
    XCTAssertThrowsError(
      try LegacyDatabase.restoreIfNeeded(
        bundle, workspaceRoot: root,
        checkpoint: { if $0 == "snapshot" { try document.encoded().write(to: json) } }))
    XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: json)), document)
  }
  func testLegacyDatabaseAmbiguousRootsAndReadonlySearch() throws {
    let bundle = try legacyBundle("nested/child.kangaroo")
    let parent = try LegacySQLFixture(root.appendingPathComponent(".kangaroo-todos.sqlite"))
    let nested = try LegacySQLFixture(root.appendingPathComponent("nested/.kangaroo-todos.sqlite"))
    try parent.insert(legacyDocument(), at: bundle, root: root)
    var different = legacyDocument()
    different["content"] = .array([.paragraph("另一个工作空间")])
    try nested.insert(different, at: bundle, root: bundle.deletingLastPathComponent())
    XCTAssertThrowsError(try LegacyDatabase.read(bundle))
    let snapshot = try LegacyDatabase.readBundle(bundle, workspaceRoot: root)
    XCTAssertEqual(snapshot.document, legacyDocument())
    XCTAssertEqual(
      DocumentSearch.matches(snapshot.document, title: "旧文档", query: "yinhang").isEmpty, false)
    XCTAssertEqual(
      FileManager.default.fileExists(atPath: bundle.appendingPathComponent("document.json").path),
      false)
    XCTAssertEqual(
      FileManager.default.fileExists(atPath: bundle.appendingPathComponent("manifest.json").path),
      false)
  }
  func testLegacyDatabaseProcessCrashRecoversWithoutDatabaseWrites() throws {
    for point in ["prepared", "write:document.json", "write:text.md", "write:manifest.json"] {
      let bundle = try legacyBundle(point.replacingOccurrences(of: ":", with: "-") + ".kangaroo")
      let db = try LegacySQLFixture(root.appendingPathComponent(".kangaroo-todos.sqlite"))
      try db.insert(legacyDocument(), at: bundle, root: root)
      let originalDatabase = try Data(contentsOf: db.url)
      let process = Process()
      process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
      process.arguments = ["--crash-legacy-restore", bundle.path, root.path, point]
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 73)
      let restored = try BundleStore(url: bundle, workspaceRoot: root)
      XCTAssertEqual(restored.originalDocument, legacyDocument())
      XCTAssertNil(restored.warning)
      XCTAssertEqual(try Data(contentsOf: db.url), originalDatabase)
    }
  }
}

extension BundleStoreTests {
  func testLegacyDatabaseCustomPathsMetadataAndMissingProjection() throws {
    let bundle = try legacyBundle()
    let db = try LegacySQLFixture(root.appendingPathComponent(".kangaroo-todos.sqlite"))
    try db.insert(legacyDocument(), at: bundle, root: root)
    let projection = bundle.appendingPathComponent("text.markdown")
    try FileManager.default.moveItem(at: bundle.appendingPathComponent("text.md"), to: projection)
    let data = try Data(contentsOf: projection)
    let manifest: JSONValue = .object([
      "futureRoot": .bool(true), "revision": .number(7),
      "createdAt": .string("2019-01-01T00:00:00Z"),
      "document": .object(["file": .string("nested/rich.json"), "future": .number(11)]),
      "markdown": .object([
        "file": .string("text.markdown"), "sha256": .string(BundleStore.hash(data)),
        "future": .number(12),
      ]),
    ])
    try manifest.encoded().write(to: bundle.appendingPathComponent("manifest.json"))
    let store = try BundleStore(url: bundle, workspaceRoot: root)
    XCTAssertEqual(store.originalDocument, legacyDocument())
    XCTAssertEqual(store.manifest["document"]["file"].string, "nested/rich.json")
    XCTAssertEqual(store.manifest["document"]["future"].int, 11)
    XCTAssertEqual(store.manifest["markdown"]["future"].int, 12)
    XCTAssertEqual(store.manifest["futureRoot"], .bool(true))
    XCTAssertEqual(store.manifest["revision"].int, 8)
    XCTAssertEqual(store.manifest["createdAt"].string, "2019-01-01T00:00:00Z")
    XCTAssertEqual(try Data(contentsOf: projection), data)
    let missing = try legacyBundle("missing.kangaroo")
    try FileManager.default.removeItem(at: missing.appendingPathComponent("text.md"))
    try db.insert(legacyDocument(), at: missing, root: root)
    let restored = try BundleStore.openCompatible(missing, workspaceRoot: root)
    XCTAssertEqual(restored.originalDocument, legacyDocument())
    XCTAssertNil(restored.warning)
    XCTAssertEqual(
      FileManager.default.fileExists(atPath: missing.appendingPathComponent("text.md").path), true)
  }
  func testLegacyDatabaseMarkdownConflictAndUnsafePathsArePreserved() throws {
    let bundle = try legacyBundle()
    let db = try LegacySQLFixture(root.appendingPathComponent(".kangaroo-todos.sqlite"))
    try db.insert(legacyDocument(), at: bundle, root: root)
    let metadata = bundle.appendingPathComponent("manifest.json")
    var manifest: JSONValue = .object(["markdown": .object(["sha256": .string("external-change")])])
    try manifest.encoded().write(to: metadata)
    XCTAssertThrowsError(try LegacyDatabase.restoreIfNeeded(bundle, workspaceRoot: root))
    XCTAssertEqual(
      FileManager.default.fileExists(atPath: bundle.appendingPathComponent("document.json").path),
      false)
    manifest = .object(["document": .object(["sha256": .string("newer-missing-revision")])])
    let mismatched = try manifest.encoded()
    try mismatched.write(to: metadata)
    XCTAssertThrowsError(try LegacyDatabase.restoreIfNeeded(bundle, workspaceRoot: root))
    XCTAssertThrowsError(try LegacyDatabase.readBundle(bundle, workspaceRoot: root))
    XCTAssertThrowsError(try LegacyImport.importDocument(from: bundle))
    XCTAssertEqual(try Data(contentsOf: metadata), mismatched)
    XCTAssertEqual(FileManager.default.fileExists(atPath: bundle.appendingPathComponent("document.json").path), false)
    for file in [".native-recovery", "./.native-recovery/body.json"] {
      manifest = .object(["document": .object(["file": .string(file)])])
      try manifest.encoded().write(to: metadata)
      XCTAssertThrowsError(try LegacyDatabase.restoreIfNeeded(bundle, workspaceRoot: root))
    }
    manifest = .object(["document": .object(["file": .string("../outside.json")])])
    try manifest.encoded().write(to: metadata)
    XCTAssertThrowsError(try LegacyDatabase.restoreIfNeeded(bundle, workspaceRoot: root))
    XCTAssertEqual(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("outside.json").path),
      false)
    try FileManager.default.removeItem(at: metadata)
    let cache = root.appendingPathComponent("symlink-cache")
    let alias = LegacyDatabase.cacheDatabase(for: root, cacheDirectory: cache)
    try FileManager.default.createDirectory(
      at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: db.url)
    XCTAssertThrowsError(
      try LegacyDatabase.read(bundle, workspaceRoot: root, cacheDirectory: cache))
    manifest = .object(["document": .object(["sha256": .string(BundleStore.hash(try legacyDocument().encoded()))])])
    try manifest.encoded().write(to: metadata)
    XCTAssertEqual(try BundleStore(url: bundle, workspaceRoot: root).originalDocument, legacyDocument())
  }
}
