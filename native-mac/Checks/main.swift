import Foundation
import KangarooCore

// A presenter observes real file-coordination claims, independent of machine or disk speed.
private final class OpenPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
  let presentedItemURL: URL?
  let presentedItemOperationQueue = OperationQueue()
  private let lock = NSLock()
  private var writers = 0
  var writerCount: Int { lock.withLock { writers } }
  init(_ url: URL) { presentedItemURL = url }
  func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
    lock.withLock { writers += 1 }
    writer(nil)
  }
}

final class BundleStoreTests {
  var root: URL!
  func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }
  func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }
  func make() throws -> BundleStore {
    try BundleStore.create(at: root.appendingPathComponent("中文.kangaroo"))
  }
  func edited(_ store: BundleStore) -> JSONValue {
    var doc = store.originalDocument
    var n = doc.children
    n.append(.paragraph("中文 👩🏽‍💻 café"))
    doc["content"] = .array(n)
    return doc
  }
  func files(_ url: URL) throws -> [Data] {
    try ["document.json", "text.md", "manifest.json"].map {
      try Data(contentsOf: url.appendingPathComponent($0))
    }
  }
  func testOpeningIntactBundleDoesNotRequestWriteAccess() throws {
    let store = try make()
    let presenter = OpenPresenter(store.url)
    NSFileCoordinator.addFilePresenter(presenter)
    defer { NSFileCoordinator.removeFilePresenter(presenter) }
    let before = try files(store.url)
    XCTAssertEqual(try BundleStore.openCompatible(store.url).originalDocument, store.originalDocument)
    XCTAssertEqual(try files(store.url), before)
    XCTAssertEqual(presenter.writerCount, 0)

    // A real save must coordinate and leaves an empty recovery directory.
    try store.save(edited(store))
    let afterSave = presenter.writerCount
    XCTAssertEqual(afterSave > 0, true)
    XCTAssertEqual(try BundleStore(url: store.url).originalDocument, store.originalDocument)
    XCTAssertEqual(try BundleStore.openCompatible(store.url).originalDocument, store.originalDocument)
    XCTAssertEqual(presenter.writerCount, afterSave)
  }
  func testNoOpSavePreservesBytes() throws {
    let s = try make()
    let before = try files(s.url)
    try s.save(s.originalDocument)
    XCTAssertEqual(try files(s.url), before)
  }
  func testNativeCommitCanReopenAndHashesMatch() throws {
    let s = try make()
    let id = s.manifest["documentId"]
    let d = edited(s)
    try s.save(d)
    let reopened = try BundleStore(url: s.url)
    XCTAssertNil(reopened.warning)
    XCTAssertEqual(reopened.originalDocument, d)
    XCTAssertEqual(reopened.manifest["revision"].int, 1)
    XCTAssertEqual(reopened.manifest["documentId"], id)
  }
  func testUnknownAttributesAndTaskScheduleSurvive() throws {
    let s = try make()
    var doc = edited(s)
    doc["futureRoot"] = .object(["large": .number(Decimal(string: "9007199254740993")!)])
    var paragraph = doc.children[1]
    paragraph["attrs"] = .object(["future": .array([.bool(true), .null])])
    doc.replace(at: [1], with: paragraph)
    let task = try JSONDecoder().decode(
      JSONValue.self,
      from: Data(
        #"{"type":"taskList","content":[{"type":"taskItem","attrs":{"checked":false,"id":"stable-task","schedule":{"startDate":"2026-11-30"}},"content":[{"type":"paragraph","content":[{"type":"text","text":"task"}]}]}]}"#
          .utf8))
    doc["content"] = .array(doc.children + [task])
    try s.save(doc)
    let reopened = try BundleStore(url: s.url)
    XCTAssertEqual(reopened.originalDocument, doc)
  }
  func testExternalEditRefusesOverwrite() throws {
    let s = try make()
    let external = Data("external".utf8)
    try external.write(to: s.url.appendingPathComponent("text.md"))
    let before = try files(s.url)
    XCTAssertThrowsError(try s.save(edited(s)))
    XCTAssertEqual(try files(s.url), before)
  }
  func testHashMismatchReadOnly() throws {
    let s = try make()
    try Data("changed".utf8).write(to: s.url.appendingPathComponent("text.md"))
    let reopened = try BundleStore(url: s.url)
    XCTAssertNotNil(reopened.warning)
    XCTAssertThrowsError(try reopened.save(edited(reopened)))
  }
  func testFailureAtEveryCommitStepRestoresOriginals() throws {
    for step in 0...2 {
      let s = try BundleStore.create(at: root.appendingPathComponent("failure\(step).kangaroo"))
      let before = try files(s.url)
      XCTAssertThrowsError(
        try s.save(edited(s), beforeWrite: { if $0 == step { throw BundleFailure("injected") } }))
      XCTAssertEqual(try files(s.url), before)
      XCTAssertEqual(s.manifest["revision"].int, 0)
    }
  }
  func testAttachmentsUntouched() throws {
    let s = try make()
    let bytes = Data([0, 1, 255, 13, 10])
    let url = s.url.appendingPathComponent("attachments/保留.bin")
    try bytes.write(to: url)
    try s.save(edited(s))
    XCTAssertEqual(try Data(contentsOf: url), bytes)
  }
  func testUnknownNodeNeverSilentlyDropsOnSave() throws {
    let s = try make()
    var d = edited(s)
    d["content"] = .array(
      d.children + [.object(["type": .string("future-node"), "secret": .string("keep")])])
    let before = try files(s.url)
    XCTAssertThrowsError(try s.save(d))
    XCTAssertEqual(try files(s.url), before)
  }
  func testPathTraversalAndSymlinksRejected() throws {
    let s = try make()
    XCTAssertThrowsError(try BundleStore.safeURL("../outside", in: s.url))
    try FileManager.default.createSymbolicLink(
      at: s.url.appendingPathComponent("link"), withDestinationURL: root)
    XCTAssertThrowsError(try BundleStore.safeURL("link/outside", in: s.url))
  }
  func testTableLayoutPreserved() throws {
    let s = try make()
    let raw = """
      {"type":"table","attrs":{"layoutMode":"fixed"},"content":[{"type":"tableRow","content":[{"type":"tableHeader","attrs":{"colwidth":[180],"colspan":1,"rowspan":1},"content":[{"type":"paragraph","content":[{"type":"text","text":"Column"}]}]}]}]}
      """
    let table = try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
    var d = s.originalDocument
    d["content"] = .array([table])
    try s.save(d)
    XCTAssertEqual(try BundleStore(url: s.url).originalDocument.children[0], table)
  }
  func testCorruptDocumentNeverFallsBackToDestructiveMarkdownImport() throws {
    let s = try make()
    try Data("{broken".utf8).write(to: s.url.appendingPathComponent("document.json"))
    XCTAssertThrowsError(try BundleStore(url: s.url))
  }
  func testNestedPathMutationKeepsSiblings() throws {
    var doc = JSONValue.emptyDocument
    let unknown: JSONValue = .object([
      "type": .string("custom"), "attrs": .object(["x": .number(42)]),
    ])
    doc["content"] = .array([.paragraph("a"), unknown])
    doc.replace(at: [0], with: .paragraph("b"))
    XCTAssertEqual(doc.children[1], unknown)
  }
  func testAliasedManifestPathsRejected() throws {
    let s = try make()
    var m = s.manifest
    m["document"]["file"] = .string("./text.md")
    try m.encoded().write(to: s.url.appendingPathComponent("manifest.json"))
    XCTAssertThrowsError(try BundleStore(url: s.url))
  }
  func testFutureVersionIsReadOnly() throws {
    let s = try make()
    var m = s.manifest
    m["formatVersion"] = .number(99)
    try m.encoded().write(to: s.url.appendingPathComponent("manifest.json"))
    let reopened = try BundleStore(url: s.url)
    XCTAssertNotNil(reopened.warning)
    XCTAssertThrowsError(try reopened.save(edited(reopened)))
  }
  func testInvalidRootCannotSave() throws {
    let s = try make()
    let before = try files(s.url)
    XCTAssertThrowsError(try s.save(.paragraph("invalid")))
    XCTAssertEqual(try files(s.url), before)
  }

}

if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--large-attachment-check" {
  do { try checkLargeAttachment(); exit(0) }
  catch { print("FAIL large attachment", error); exit(1) }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--concurrent-writer" {
  do { exit(try raceWriterClient(CommandLine.arguments[2], CommandLine.arguments[3])) }
  catch { print("FAIL concurrent writer", error); exit(1) }
}
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--asset-name-cases" {
  do {
    let rows = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
    let paths = try rows.map { row -> JSONValue in
      let root = URL(fileURLWithPath: row["root"].string)
      let staged = Dictionary(uniqueKeysWithValues: row["staged"].array.map { ($0.string, Data()) })
      let directories = Set(row["directories"].array.map { $0.string })
      let path: String
      if row["mode"].string == "image" {
        path = try AttachmentNames.image(root: root, staged: staged, directories: directories, date: ISO8601DateFormatter().date(from: row["date"].string)!, nonce: row["nonce"].string)
      } else { path = try AttachmentNames.unique(filename: row["name"].string, root: root, staged: staged, directories: directories, image: row["mode"].string == "copy-image") }
      return .string(path)
    }
    try JSONValue.array(paths).encoded().write(to: URL(fileURLWithPath: CommandLine.arguments[3])); exit(0)
  } catch { print(error); exit(1) }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--search-cases" {
  do {
    try runSearchCases(input: URL(fileURLWithPath: CommandLine.arguments[2]), output: URL(fileURLWithPath: CommandLine.arguments[3]))
    exit(0)
  } catch { print(error); exit(1) }
}

if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--crash-save-as" {
  do {
    let source = try BundleStore(url: URL(fileURLWithPath: CommandLine.arguments[2]))
    let target = URL(fileURLWithPath: CommandLine.arguments[3])
    let phase = CommandLine.arguments[4]
    var document = source.originalDocument
    document["content"] = .array(document.children + [.paragraph("crash snapshot 中文")])
    _ = try source.saveAs(document, to: target, replacing: BundleDestination.inspect(target),
      checkpoint: { if $0 == phase { _exit(73) } }, afterPublish: { if phase == "published" { _exit(73) } })
    exit(2)
  } catch { print(error); exit(3) }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--block-cases" {
  do {
    try runBlockCases(input: URL(fileURLWithPath: CommandLine.arguments[2]), output: URL(fileURLWithPath: CommandLine.arguments[3]))
    exit(0)
  } catch { print(error); exit(1) }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--link-target-cases" {
  do {
    let rows = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
    let results = rows.map { row -> JSONValue in
      do {
        guard let target = try LinkTarget.resolve(row["href"].string, document: URL(fileURLWithPath: row["document"].string), home: URL(fileURLWithPath: row["home"].string)) else { return .null }
        return .object(["type": .string(target.isFile ? "path" : "external"), "value": .string(target.isFile ? target.url.path : target.url.absoluteString)])
      } catch { return .object(["error": .bool(true)]) }
    }
    try JSONValue.array(results).encoded().write(to: URL(fileURLWithPath: CommandLine.arguments[3])); exit(0)
  } catch { print(error); exit(1) }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--link-cases" {
  do {
    let input = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
    let output = try input.map { row -> JSONValue in
      switch row["op"].string {
      case "compose": return .string(EditableLinks.compose(label: row["label"].string, href: row["href"].string, title: row["title"].string))
      case "normalize": return try EditableLinks.normalize(row["block"])
      case "render": return .string(try Markdown.render(row["block"]))
      default: return .array(EditableLinks.matches(row["text"].string).map {
        .object(["source": .string($0.source), "label": .string($0.parsed.displayLabel), "href": .string($0.parsed.href), "title": .string($0.parsed.title), "index": .number(Decimal($0.range.location))])
      })
      }
    }
    try JSONValue.array(output).encoded().write(to: URL(fileURLWithPath: CommandLine.arguments[3]))
    exit(0)
  } catch { print(error); exit(1) }
}

if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--crash-legacy-restore" {
  do {
    try LegacyDatabase.restoreIfNeeded(URL(fileURLWithPath: CommandLine.arguments[2]), workspaceRoot: URL(fileURLWithPath: CommandLine.arguments[3]), checkpoint: { if $0 == CommandLine.arguments[4] { _exit(73) } })
    exit(2)
  } catch { print(error); exit(3) }
}

if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--crash-import" {
  do {
    _ = try LegacyImport.importDocument(from: URL(fileURLWithPath: CommandLine.arguments[2]), to: URL(fileURLWithPath: CommandLine.arguments[3]), checkpoint: { if $0 == CommandLine.arguments[4] { _exit(73) } })
    exit(2)
  } catch { print(error); exit(3) }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--markdown-cases" {
  do {
    try runMarkdownCases(input: URL(fileURLWithPath: CommandLine.arguments[2]), output: URL(fileURLWithPath: CommandLine.arguments[3]))
    exit(0)
  } catch { print(error); exit(1) }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--html-cases" {
  do {
    try runHTMLCases(
      input: URL(fileURLWithPath: CommandLine.arguments[2]),
      output: URL(fileURLWithPath: CommandLine.arguments[3]))
    exit(0)
  } catch {
    print(error)
    exit(1)
  }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--plain-paste-cases" {
  let input = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
  let samples = try JSONDecoder().decode([String].self, from: input)
  let result = try samples.map { try DocumentModel.plainPaste($0, in: .emptyDocument, at: 1) }
  try JSONEncoder().encode(result).write(to: URL(fileURLWithPath: CommandLine.arguments[3]))
  exit(0)
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--table-clipboard-cases" {
  do {
    try runTableClipboardCases(
      input: URL(fileURLWithPath: CommandLine.arguments[2]),
      output: URL(fileURLWithPath: CommandLine.arguments[3]))
    exit(0)
  } catch {
    print(error)
    exit(1)
  }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--document-cases" {
  do {
    try runDocumentCases(
      input: URL(fileURLWithPath: CommandLine.arguments[2]),
      output: URL(fileURLWithPath: CommandLine.arguments[3]))
    exit(0)
  } catch {
    print(error)
    exit(1)
  }
}

// Export actual Swift operation results for the original ProseMirror table validator.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--table-fixtures" {
  do {
    let base = BundleStoreTests().sampleTable()
    let merged = try TableEditing.merge(base, rows: 1...2, columns: 1...2)
    let cases: [(String, JSONValue)] = [
      ("original", base), ("merged", merged),
      ("insertRowInsideSpan", try TableEditing.insertRow(merged, at: 2)),
      ("insertColumnInsideSpan", try TableEditing.insertColumn(merged, at: 2)),
      ("deleteRowAnchor", try TableEditing.deleteRow(merged, at: 1)!),
      ("deleteColumnAnchor", try TableEditing.deleteColumn(merged, at: 1)!),
      ("split", try TableEditing.split(merged, row: 2, column: 2)),
      ("resize", try TableEditing.resizeColumn(merged, column: 2, width: 237)),
    ]
    let fixtures = try cases.map { name, table -> JSONValue in
      .object([
        "name": .string(name), "table": table, "markdown": .string(try Markdown.render(table)),
      ])
    }
    try JSONValue.array(fixtures).encoded().write(
      to: URL(fileURLWithPath: CommandLine.arguments[2]))
    exit(0)
  } catch {
    print(error)
    exit(1)
  }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--crash-directory-assets" {
  do {
    let store = try BundleStore(url: URL(fileURLWithPath: CommandLine.arguments[2]))
    let step = Int(CommandLine.arguments[3])!
    let suite = BundleStoreTests()
    let tree = BundleStoreTests().directoryTree
    try store.save(
      suite.directoryDocument(), assets: tree.files, directories: tree.directories,
      beforeWrite: { if step == -1 && $0 == 0 { _exit(73) } },
      afterWrite: { if $0 == step { _exit(73) } })
    exit(2)
  } catch {
    print(error)
    exit(3)
  }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--rename-cases" {
  do {
    let rows = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
    let results = try rows.map { row in
      try AttachmentReferences.rename(row["document"], root: URL(fileURLWithPath: row["root"].string), from: URL(fileURLWithPath: row["source"].string), to: URL(fileURLWithPath: row["destination"].string), directory: row["directory"] == .bool(true))
    }
    try JSONValue.array(results).encoded().write(to: URL(fileURLWithPath: CommandLine.arguments[3])); exit(0)
  } catch { print(error); exit(1) }
}

if CommandLine.arguments.count == 4, ["--trash-delete", "--trash-restore", "--trash-permanent", "--trash-empty"].contains(CommandLine.arguments[1]) {
  do {
    let bundle = try BundleStore(url: URL(fileURLWithPath: CommandLine.arguments[2]))
    let trash = TrashStore(root: bundle.url.deletingLastPathComponent())
    if CommandLine.arguments[1] == "--trash-empty" {
      try trash.empty(); print("empty")
    } else if CommandLine.arguments[1] == "--trash-delete" {
      print(try trash.trashAttachment(CommandLine.arguments[3], bundle: bundle).metadataPath)
    } else {
      guard let item = try trash.items().first(where: { URL(fileURLWithPath: $0.metadataPath).resolvingSymlinksInPath() == URL(fileURLWithPath: CommandLine.arguments[3]).resolvingSymlinksInPath() }) else { throw BundleFailure("Missing trash item") }
      if CommandLine.arguments[1] == "--trash-permanent" { try trash.permanentlyDelete([item]); print("deleted") }
      else { print(try trash.restore(item).path) }
    }
    exit(0)
  } catch { print(error); exit(1) }
}

if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--trash-cleanup" {
  do {
    let bundle = URL(fileURLWithPath: CommandLine.arguments[2])
    print(try TrashStore(root: bundle.deletingLastPathComponent()).cleanup(retentionDays: Int(CommandLine.arguments[3])!, now: Date(timeIntervalSince1970: Double(CommandLine.arguments[4])!)))
    exit(0)
  } catch { print(error); exit(1) }
}

if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--crash-trash-removal" {
  do {
    let bundle = try BundleStore(url: URL(fileURLWithPath: CommandLine.arguments[2]))
    let trash = TrashStore(root: bundle.url.deletingLastPathComponent())
    let step = Int(CommandLine.arguments[3])!
    let checkpoint: (Int) throws -> Void = { if $0 == step { _exit(73) } }
    if CommandLine.arguments[4] == "empty" { try trash.empty(afterStep: checkpoint) }
    else { try trash.permanentlyDelete(trash.items(), afterStep: checkpoint) }
    exit(2)
  } catch { print(error); exit(3) }
}

if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--crash-trash" {
  do {
    let bundle = try BundleStore(url: URL(fileURLWithPath: CommandLine.arguments[2]))
    let trash = TrashStore(root: bundle.url.deletingLastPathComponent())
    let step = Int(CommandLine.arguments[3])!
    let checkpoint: (Int) throws -> Void = { if $0 == step { _exit(73) } }
    if CommandLine.arguments[4] == "restore" {
      guard let item = try trash.items().first else { throw BundleFailure("Missing item for trash restore checkpoint") }
      try trash.restore(item, afterStep: checkpoint)
    }
    else { _ = try trash.trashAttachment("attachments/资料", bundle: bundle, afterStep: checkpoint) }
    exit(2)
  } catch { print(error); exit(3) }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--crash-rename" {
  do {
    let store = try BundleStore(url: URL(fileURLWithPath: CommandLine.arguments[2]))
    let step = Int(CommandLine.arguments[3])!
    let next = try BundleStoreTests().renamedDirectoryDocument(store.originalDocument, root: store.url)
    let action = try AttachmentRename.prepare(from: "attachments/资料", to: "attachments/新名字", in: store.url)
    try store.save(next, renaming: action, beforeWrite: { if step == -1 && $0 == 0 { _exit(73) } }, afterWrite: { if $0 == step { _exit(73) } })
    exit(2)
  } catch { print(error); exit(3) }
}

// Independent process exits without unwinding save/rollback, simulating a crash.
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--crash-assets" {
  do {
    let store = try BundleStore(url: URL(fileURLWithPath: CommandLine.arguments[2]))
    let step = Int(CommandLine.arguments[3])!
    try store.save(
      BundleStoreTests().assetDocument(), assets: ["attachments/报告 100%.pdf": Data([0, 1, 255])],
      beforeWrite: { if step == -1 && $0 == 0 { _exit(73) } },
      afterWrite: { if $0 == step { _exit(73) } })
    exit(2)
  } catch {
    print(error)
    exit(3)
  }
}
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--crash-save" {
  do {
    let store = try BundleStore(url: URL(fileURLWithPath: CommandLine.arguments[2]))
    let step = Int(CommandLine.arguments[3])!
    var document = store.originalDocument
    document["content"] = .array(document.children + [.paragraph("crash recovery 中文 👩🏽‍💻")])
    try store.save(
      document, beforeWrite: { if step == -1 && $0 == 0 { _exit(73) } },
      afterWrite: { if $0 == step { _exit(73) } })
    exit(2)
  } catch {
    print(error)
    exit(3)
  }
}

extension BundleStoreTests {
  func crash(_ store: BundleStore, at step: Int) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = ["--crash-save", store.url.path, String(step)]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 73)
  }
  func testProcessCrashAtEveryStageRecovers() throws {
    for step in -1...2 {
      let store = try BundleStore.create(at: root.appendingPathComponent("stage-\(step).kangaroo"))
      let before = try files(store.url)
      try crash(store, at: step)
      let reopened = try BundleStore.openCompatible(store.url)
      XCTAssertNil(reopened.warning)
      if step == 0 { XCTAssertNotNil(reopened.recoveryNotice) }
      if step == -1 {
        XCTAssertEqual(try files(store.url), before)
      } else {
        XCTAssertEqual(reopened.manifest["revision"].int, 1)
        XCTAssertEqual(reopened.originalDocument.children.last, .paragraph("crash recovery 中文 👩🏽‍💻"))
      }
      let stable = try files(store.url)
      _ = try BundleStore(url: store.url)
      XCTAssertEqual(try files(store.url), stable)
    }
  }
  func testCrashFollowedByExternalEditNeverOverwrites() throws {
    let store = try make()
    try crash(store, at: 0)
    try Data("外部更新".utf8).write(to: store.url.appendingPathComponent("text.md"))
    let before = try files(store.url)
    XCTAssertThrowsError(try BundleStore(url: store.url))
    XCTAssertEqual(try files(store.url), before)
    let records = try FileManager.default.contentsOfDirectory(
      at: store.url.appendingPathComponent(".native-recovery"), includingPropertiesForKeys: nil)
    XCTAssertEqual(records.count, 1)
  }
  func testRecoveryWithOriginallyMissingFiles() throws {
    let store = try make()
    try FileManager.default.removeItem(at: store.url.appendingPathComponent("manifest.json"))
    try FileManager.default.removeItem(at: store.url.appendingPathComponent("text.md"))
    let legacy = try BundleStore(url: store.url)
    try crash(legacy, at: 0)
    let reopened = try BundleStore(url: store.url)
    XCTAssertNil(reopened.warning)
    XCTAssertEqual(reopened.originalDocument.children.last, .paragraph("crash recovery 中文 👩🏽‍💻"))
  }
  func testTamperedRecoveryRecordCannotWrite() throws {
    let store = try make()
    try crash(store, at: 0)
    let directory = store.url.appendingPathComponent(".native-recovery")
    let folder = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil)[0]
    let record = folder.appendingPathComponent("transaction.json")
    var value = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: record))
    var entries = value["entries"].array
    entries[0]["path"] = .string("../outside.json")
    value["entries"] = .array(entries)
    try value.encoded().write(to: record)
    let before = try files(store.url)
    XCTAssertThrowsError(try BundleStore(url: store.url))
    XCTAssertEqual(try files(store.url), before)
    XCTAssertEqual(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("outside.json").path),
      false)
  }
  func testPostWriteErrorsRollbackEveryStage() throws {
    for stage in 0...2 {
      let store = try BundleStore.create(
        at: root.appendingPathComponent("rollback-\(stage).kangaroo"))
      let before = try files(store.url)
      XCTAssertThrowsError(
        try store.save(
          edited(store), afterWrite: { if $0 == stage { throw BundleFailure("injected") } }))
      XCTAssertEqual(try files(store.url), before)
      XCTAssertNil(try BundleStore(url: store.url).warning)
    }
  }
  func testInvalidPathDoesNotResolveToAncestor() throws {
    let document = JSONValue.emptyDocument
    XCTAssertEqual(document.node(at: [40]), .null)
    XCTAssertEqual(document.node(at: [0, 40]), .null)
  }
}

var failures = 0
func XCTAssertEqual<T: Equatable>(
  _ lhs: @autoclosure () throws -> T, _ rhs: @autoclosure () throws -> T,
  file: StaticString = #filePath, line: UInt = #line
) {
  do {
    let actual = try lhs(), expected = try rhs()
    if actual != expected {
      failures += 1
      if let code = actual as? Int32, let wanted = expected as? Int32 {
        print("FAIL equality", file, line, "actual", code, "expected", wanted)
      } else {
        print("FAIL equality", file, line)
      }
    }
  } catch {
    failures += 1
    print("FAIL", error)
  }
}
func XCTAssertNil<T>(_ value: T?) {
  if value != nil {
    failures += 1
    print("FAIL expected nil")
  }
}
func XCTAssertNotNil<T>(_ value: T?) {
  if value == nil {
    failures += 1
    print("FAIL expected value")
  }
}
func XCTAssertThrowsError<T>(_ operation: @autoclosure () throws -> T) {
  do {
    _ = try operation()
    failures += 1
    print("FAIL expected error")
  } catch {}
}
let suite = BundleStoreTests()
let tests: [(String, () throws -> Void)] = [
  ("testAttachmentNamesPreserveBasenameAndReserveEveryNamespace", suite.testAttachmentNamesPreserveBasenameAndReserveEveryNamespace),
  ("testAttachmentImageNamesMatchTimestampNonceAndHistoryReservations", suite.testAttachmentImageNamesMatchTimestampNonceAndHistoryReservations),
  ("testForeignAssetSameRelativePathGetsIndependentIdentity", suite.testForeignAssetSameRelativePathGetsIndependentIdentity),

  ("testPermanentTrashDeletionAndEmptyIncludeOrphans", suite.testPermanentTrashDeletionAndEmptyIncludeOrphans),
  ("testPermanentTrashCrashRecoveryEveryEntry", suite.testPermanentTrashCrashRecoveryEveryEntry),
  ("testPermanentTrashExternalChangeStopsRecovery", suite.testPermanentTrashExternalChangeStopsRecovery),
  ("testTrashRetentionBoundariesUnknownDatesAndNever", suite.testTrashRetentionBoundariesUnknownDatesAndNever),

  ("testTrashPreservesDocumentAndDirectoryTree", suite.testTrashPreservesDocumentAndDirectoryTree),
  ("testTrashLegacyMetadataAndRestoreCollisions", suite.testTrashLegacyMetadataAndRestoreCollisions),
  ("testTrashRealCrashRecoveryEveryStep", suite.testTrashRealCrashRecoveryEveryStep),
  ("testTrashExternalConflictRetainsRecovery", suite.testTrashExternalConflictRetainsRecovery),
  ("testTrashRejectsUnsafePathsAndPreservesForeignMetadata", suite.testTrashRejectsUnsafePathsAndPreservesForeignMetadata),

  ("testAttachmentRenamePreservesDirectoriesIdentityAndReferences", suite.testAttachmentRenamePreservesDirectoriesIdentityAndReferences),
  ("testAttachmentRenameFailureRollsBackEveryStep", suite.testAttachmentRenameFailureRollsBackEveryStep),
  ("testAttachmentRenameCrashRecoveryEveryStep", suite.testAttachmentRenameCrashRecoveryEveryStep),
  ("testAttachmentRenameRejectsConflictsAndUnsafePaths", suite.testAttachmentRenameRejectsConflictsAndUnsafePaths),
  ("testDirectorySnapshotIncludesEmptyFoldersAndVerifiesSource", suite.testDirectorySnapshotIncludesEmptyFoldersAndVerifiesSource),
  ("testDirectorySaveAndSaveAsPreserveTreeAndIdentity", suite.testDirectorySaveAndSaveAsPreserveTreeAndIdentity),
  ("testEmptyDirectoryOnlySaveCreatesMissingAttachmentRoot", suite.testEmptyDirectoryOnlySaveCreatesMissingAttachmentRoot),
  ("testDirectoryClipboardKeepsNestedReferencesAndSnapshots", suite.testDirectoryClipboardKeepsNestedReferencesAndSnapshots),
  ("testDirectoryFailureRollbackEveryStep", suite.testDirectoryFailureRollbackEveryStep),
  ("testDirectoryCrashRecoveryEveryStep", suite.testDirectoryCrashRecoveryEveryStep),
  ("testDirectoryExternalConflictPreservesForeignFiles", suite.testDirectoryExternalConflictPreservesForeignFiles),
  ("testEditableLinksPreserveFormattingMetadataAndMappedAssets", suite.testEditableLinksPreserveFormattingMetadataAndMappedAssets),
  ("testLegacyDatabaseCustomPathsMetadataAndMissingProjection", suite.testLegacyDatabaseCustomPathsMetadataAndMissingProjection),
  ("testLegacyDatabaseMarkdownConflictAndUnsafePathsArePreserved", suite.testLegacyDatabaseMarkdownConflictAndUnsafePathsArePreserved),
  ("testLegacyDatabaseRestoresRichDocumentWithoutTouchingDatabase", suite.testLegacyDatabaseRestoresRichDocumentWithoutTouchingDatabase),
  ("testLegacyDatabaseRelocationRequiresUniqueIdentityAndDigest", suite.testLegacyDatabaseRelocationRequiresUniqueIdentityAndDigest),
  ("testLegacyDatabaseCachePriorityAndImportMarker", suite.testLegacyDatabaseCachePriorityAndImportMarker),
  ("testLegacyDatabaseReadsUncheckpointedWAL", suite.testLegacyDatabaseReadsUncheckpointedWAL),
  ("testLegacyDatabaseNeverMasksCorruptRichFilesOrRows", suite.testLegacyDatabaseNeverMasksCorruptRichFilesOrRows),
  ("testLegacyDatabaseRestoreRollsBackEveryFailure", suite.testLegacyDatabaseRestoreRollsBackEveryFailure),
  ("testLegacyDatabaseDetectsConcurrentDatabaseAndFileChanges", suite.testLegacyDatabaseDetectsConcurrentDatabaseAndFileChanges),
  ("testLegacyDatabaseAmbiguousRootsAndReadonlySearch", suite.testLegacyDatabaseAmbiguousRootsAndReadonlySearch),
  ("testLegacyDatabaseProcessCrashRecoversWithoutDatabaseWrites", suite.testLegacyDatabaseProcessCrashRecoversWithoutDatabaseWrites),

  ("testLegacyMarkdownBundleAndDatabaseGuards", suite.testLegacyMarkdownBundleAndDatabaseGuards),
  ("testLegacyImportProcessCrashNeverPublishesPartialDocument", suite.testLegacyImportProcessCrashNeverPublishesPartialDocument),
  ("testMarkdownImportLinksMathAndLiteralCode", suite.testMarkdownImportLinksMathAndLiteralCode),
  ("testTypedOrderedListProjectionAndRecovery", suite.testTypedOrderedListProjectionAndRecovery),
  ("testStandaloneMarkdownSourceEdits", suite.testStandaloneMarkdownSourceEdits),
  ("testStandaloneMarkdownGuards", suite.testStandaloneMarkdownGuards),
  ("testStandaloneMarkdownAssets", suite.testStandaloneMarkdownAssets),
  ("testMarkdownFileImportCopiesResourcesAndPreservesSource", suite.testMarkdownFileImportCopiesResourcesAndPreservesSource),
  ("testTextBundleImportPreservesRichMetadataAndAllResources", suite.testTextBundleImportPreservesRichMetadataAndAllResources),
  ("testLegacyImportFailureNeverPublishesOrModifiesSource", suite.testLegacyImportFailureNeverPublishesOrModifiesSource),
  ("testLegacyImportRejectsSymlinksAndDestinationRaces", suite.testLegacyImportRejectsSymlinksAndDestinationRaces),

  ("testNativeThemePaletteCompleteness", suite.testNativeThemePaletteCompleteness),
  ("testSearchUnicodeRangesAndFolding", suite.testSearchUnicodeRangesAndFolding),
  ("testSearchPinyinRankingAndPolyphonicWords", suite.testSearchPinyinRankingAndPolyphonicWords),
  ("testDocumentSearchFindsNestedTasksAndPreservesData", suite.testDocumentSearchFindsNestedTasksAndPreservesData),
  ("testSaveAsProcessCrashNeverExposesPartialCopy", suite.testSaveAsProcessCrashNeverExposesPartialCopy),
  ("testSaveAsPreservesRichDocumentAndResources", suite.testSaveAsPreservesRichDocumentAndResources),
  ("testConflictCopyPreservesHeadingAndSourceIdentity", suite.testConflictCopyPreservesHeadingAndSourceIdentity),
  ("testRecoveryCopyUsesOnlyLocalDataWhenSourceIsLost", suite.testRecoveryCopyUsesOnlyLocalDataWhenSourceIsLost),
  ("testSaveAsAtomicReplacementAndDestinationChanges", suite.testSaveAsAtomicReplacementAndDestinationChanges),
  ("testSaveAsRejectsUnsafeAndIncompleteSources", suite.testSaveAsRejectsUnsafeAndIncompleteSources),
  ("testSaveAsDetectsSourceChangesAndCopyFailure", suite.testSaveAsDetectsSourceChangesAndCopyFailure),
  ("testSaveAsTitleKeepsRichMetadataAndCustomPaths", suite.testSaveAsTitleKeepsRichMetadataAndCustomPaths),
  ("testBlockWrappersPreserveMetadataAndSelection", suite.testBlockWrappersPreserveMetadataAndSelection),
  ("testTaskHeadingLiftRetainsNestedContent", suite.testTaskHeadingLiftRetainsNestedContent),
  ("testTaskHeadingRetainsSelection", suite.testTaskHeadingRetainsSelection),
  ("testTaskLiftDoesNotDuplicateIdentityAndSchedule", suite.testTaskLiftDoesNotDuplicateIdentityAndSchedule),
  ("testHTMLFormattingListsTablesAndUnicode", suite.testHTMLFormattingListsTablesAndUnicode),
  ("testOfficeEquationsAndEmbeddedPicture", suite.testOfficeEquationsAndEmbeddedPicture),
  ("testHTMLClipboardHeaderTasksMathAndBaseURL", suite.testHTMLClipboardHeaderTasksMathAndBaseURL),
  ("testHTMLWordListsAndClassStyles", suite.testHTMLWordListsAndClassStyles),
  ("testHTMLSpreadsheetWidthsAndListRestart", suite.testHTMLSpreadsheetWidthsAndListRestart),
  (
    "testHTMLDoesNotExecuteOrExpandExternalContent",
    suite.testHTMLDoesNotExecuteOrExpandExternalContent
  ),
  (
    "testTableClipboardMetadataTSVAndSpanClipping",
    suite.testTableClipboardMetadataTSVAndSpanClipping
  ),
  (
    "testLegacyInlineMediaMigration", suite.testLegacyInlineMediaMigration
  ),
  (
    "testMediaResizeRetainsIdentityAndOriginalImageSemantics",
    suite.testMediaResizeRetainsIdentityAndOriginalImageSemantics
  ),
  (
    "testMediaRangeDeleteRetainsContainerAndSibling",
    suite.testMediaRangeDeleteRetainsContainerAndSibling
  ),
  (
    "testAssetSnapshotTransferPreservesReferencesAndMetadata",
    suite.testAssetSnapshotTransferPreservesReferencesAndMetadata
  ),
  ("testAssetFailuresRollbackAtEveryWrite", suite.testAssetFailuresRollbackAtEveryWrite),
  ("testAssetConflictsAndUnsafePathsNeverWrite", suite.testAssetConflictsAndUnsafePathsNeverWrite),
  (
    "testUnreferencedAssetsAreNotSavedAndRedoCanReuseFiles",
    suite.testUnreferencedAssetsAreNotSavedAndRedoCanReuseFiles
  ),
  ("testAssetCrashRecoveryAndExternalConflict", suite.testAssetCrashRecoveryAndExternalConflict),
  (
    "testDocumentCrossParagraphReplacementPreservesFormatting",
    suite.testDocumentCrossParagraphReplacementPreservesFormatting
  ),
  ("testRangePastePreservesDefiningStructureAndMetadata", suite.testRangePastePreservesDefiningStructureAndMetadata),
  ("testRangeDeleteStartsOfBlocksRetainsFollowingIdentity", suite.testRangeDeleteStartsOfBlocksRetainsFollowingIdentity),
  ("testDocumentSliceReinsertionIsLossless", suite.testDocumentSliceReinsertionIsLossless),
  (
    "testDocumentUnicodeOffsetsCannotSplitSurrogates",
    suite.testDocumentUnicodeOffsetsCannotSplitSurrogates
  ),
  (
    "testDocumentMultilinePasteAndSelectAllReplacement",
    suite.testDocumentMultilinePasteAndSelectAllReplacement
  ),
  (
    "testDocumentInvalidReplacementCannotBreakTables",
    suite.testDocumentInvalidReplacementCannotBreakTables
  ),
  ("testTableSpanGridAndContentPreservation", suite.testTableSpanGridAndContentPreservation),
  (
    "testTableInsertDeleteInsideSpanIsReversible", suite.testTableInsertDeleteInsideSpanIsReversible
  ),
  (
    "testDeletingSpanAnchorKeepsRemainingContent", suite.testDeletingSpanAnchorKeepsRemainingContent
  ),
  ("testTableSplitAndResizePreserveMetadata", suite.testTableSplitAndResizePreserveMetadata),
  ("testTableLayoutWideColumnsSurviveStructuralEdits", suite.testTableLayoutWideColumnsSurviveStructuralEdits),
  ("testTableStructureKeepsMetadataAndBundleCompatibility", suite.testTableStructureKeepsMetadataAndBundleCompatibility),
  ("testTableStructureLimitsAndMergedRowRepair", suite.testTableStructureLimitsAndMergedRowRepair),
  ("testTableTabSelectionLimitsAndOpaqueMetadata", suite.testTableTabSelectionLimitsAndOpaqueMetadata),
  ("testCrossTableDeleteAnchorAndNormalization", suite.testCrossTableDeleteAnchorAndNormalization),
  ("testTableToolbarPreservesSpansAndMetadata", suite.testTableToolbarPreservesSpansAndMetadata),
  ("testTableInsertionPreservesOpaqueNodesAndRejectsInvalidContext", suite.testTableInsertionPreservesOpaqueNodesAndRejectsInvalidContext),
  (
    "testTableRejectsOverlapsHolesAndPartialMerges",
    suite.testTableRejectsOverlapsHolesAndPartialMerges
  ),
  (
    "testTableEveryInsertionBoundaryPreservesExistingCells",
    suite.testTableEveryInsertionBoundaryPreservesExistingCells
  ),
  ("testMergedTableSurvivesBundleSave", suite.testMergedTableSurvivesBundleSave),
  ("testExportProjectionPreservesLinkLabelsAndSource", suite.testExportProjectionPreservesLinkLabelsAndSource),
  ("testPortableMarkdownExport", suite.testPortableMarkdownExport),
  ("testExportAttachmentsAndMissingImagesAreExplicit", suite.testExportAttachmentsAndMissingImagesAreExplicit),
  ("testExportLinkPolicyAndMixedAttachmentLabel", suite.testExportLinkPolicyAndMixedAttachmentLabel),
  ("testOpeningIntactBundleDoesNotRequestWriteAccess", suite.testOpeningIntactBundleDoesNotRequestWriteAccess),
  ("testConcurrentWriters", suite.testConcurrentWriters),
  ("testNoOpSavePreservesBytes", suite.testNoOpSavePreservesBytes),
  ("testDetachedSaveKeepsEditorBaselineIndependent", suite.testDetachedSaveKeepsEditorBaselineIndependent),
  ("testDetachedSaveDoesNotAdoptExternalBaseline", suite.testDetachedSaveDoesNotAdoptExternalBaseline),
  ("testSyncReplacingWrittenFileDoesNotReportSuccess", suite.testSyncReplacingWrittenFileDoesNotReportSuccess),
  ("testDetachedSavedBundleCanSaveAsWithEncodedURL", suite.testDetachedSavedBundleCanSaveAsWithEncodedURL),
  ("testNativeCommitCanReopenAndHashesMatch", suite.testNativeCommitCanReopenAndHashesMatch),
  (
    "testUnknownAttributesAndTaskScheduleSurvive", suite.testUnknownAttributesAndTaskScheduleSurvive
  ),
  ("testExternalEditRefusesOverwrite", suite.testExternalEditRefusesOverwrite),
  ("testHashMismatchReadOnly", suite.testHashMismatchReadOnly),
  (
    "testFailureAtEveryCommitStepRestoresOriginals",
    suite.testFailureAtEveryCommitStepRestoresOriginals
  ),
  ("testAttachmentsUntouched", suite.testAttachmentsUntouched),
  ("testUnknownNodeNeverSilentlyDropsOnSave", suite.testUnknownNodeNeverSilentlyDropsOnSave),
  ("testPathTraversalAndSymlinksRejected", suite.testPathTraversalAndSymlinksRejected),
  ("testTableLayoutPreserved", suite.testTableLayoutPreserved),
  (
    "testCorruptDocumentNeverFallsBackToDestructiveMarkdownImport",
    suite.testCorruptDocumentNeverFallsBackToDestructiveMarkdownImport
  ),
  ("testNestedPathMutationKeepsSiblings", suite.testNestedPathMutationKeepsSiblings),
  ("testAliasedManifestPathsRejected", suite.testAliasedManifestPathsRejected),
  ("testFutureVersionIsReadOnly", suite.testFutureVersionIsReadOnly),
  ("testInvalidRootCannotSave", suite.testInvalidRootCannotSave),
  ("testProcessCrashAtEveryStageRecovers", suite.testProcessCrashAtEveryStageRecovers),
  (
    "testCrashFollowedByExternalEditNeverOverwrites",
    suite.testCrashFollowedByExternalEditNeverOverwrites
  ),
  ("testRecoveryWithOriginallyMissingFiles", suite.testRecoveryWithOriginallyMissingFiles),
  ("testTamperedRecoveryRecordCannotWrite", suite.testTamperedRecoveryRecordCannotWrite),
  ("testPostWriteErrorsRollbackEveryStage", suite.testPostWriteErrorsRollbackEveryStage),
  ("testInvalidPathDoesNotResolveToAncestor", suite.testInvalidPathDoesNotResolveToAncestor),
  (
    "testTaskSplitDoesNotDuplicateIdentityOrSchedule",
    suite.testTaskSplitDoesNotDuplicateIdentityOrSchedule
  ),
  ("testTaskEndEnterPreservesNestedSubtree", suite.testTaskEndEnterPreservesNestedSubtree),
  ("testIndentThenLiftIsLossless", suite.testIndentThenLiftIsLossless),
  ("testLiftKeepsFollowingNestedItemsInOrder", suite.testLiftKeepsFollowingNestedItemsInOrder),
  ("testEmptyListExitPreservesOrderedNumbering", suite.testEmptyListExitPreservesOrderedNumbering),
  ("testListCommandsRejectInvalidContext", suite.testListCommandsRejectInvalidContext),
]
for (name, test) in tests {
  let before = failures
  do {
    try suite.setUpWithError()
    try test()
    try suite.tearDownWithError()
  } catch {
    failures += 1
    print("FAIL", name, error)
  }
  if failures == before { print("PASS", name) }
}
print("Executed \(tests.count) checks; failures: \(failures)")
exit(failures == 0 ? 0 : 1)
