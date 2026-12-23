import Foundation
import KangarooCore

extension BundleStoreTests {
  func testTrashPreservesDocumentAndDirectoryTree() throws {
    let store = try make()
    try store.save(
      directoryDocument(), assets: directoryTree.files, directories: directoryTree.directories)
    let before = try files(store.url)
    XCTAssertEqual(
      AttachmentReferences.count(
        in: directoryDocument(), root: store.url,
        source: store.url.appendingPathComponent("attachments/资料")), 1)
    let trash = TrashStore(root: root)
    let item = try trash.trashAttachment("attachments/资料", bundle: store)
    XCTAssertEqual(try files(store.url), before)
    XCTAssertEqual(try trash.items().map(\.id), [item.id])
    XCTAssertEqual(item.metadata["relativePath"].string, "中文.kangaroo/attachments/资料")
    XCTAssertEqual(item.metadata["isDirectory"], .bool(true))
    XCTAssertEqual(
      FileManager.default.fileExists(
        atPath: store.url.appendingPathComponent("attachments/资料").path), false)
    let restored = try trash.restore(item)
    XCTAssertEqual(restored.lastPathComponent, "资料")
    XCTAssertEqual(
      try DocumentAssets.captureTree(directoryDocument().children, root: store.url), directoryTree)
    XCTAssertEqual(try files(store.url), before)
    XCTAssertEqual(try trash.items().count, 0)
  }
  func testTrashLegacyMetadataAndRestoreCollisions() throws {
    let store = try make()
    let trash = TrashStore(root: root)
    let source = store.url.appendingPathComponent("attachments/空格 #%.bin")
    try Data([0, 255, 10]).write(to: source)
    let item = try trash.trashAttachment("attachments/空格 #%.bin", bundle: store)
    try Data("external".utf8).write(to: source)
    let restored = try trash.restore(item)
    XCTAssertEqual(restored.lastPathComponent, "空格 #% restored 1.bin")
    XCTAssertEqual(try Data(contentsOf: restored), Data([0, 255, 10]))
    XCTAssertEqual(try Data(contentsOf: source), Data("external".utf8))
    let legacy = root.appendingPathComponent("回收站/items/old")
    try FileManager.default.createDirectory(
      at: legacy.appendingPathComponent("payload"), withIntermediateDirectories: true)
    try Data("old".utf8).write(to: legacy.appendingPathComponent("payload/legacy.bin"))
    let old: JSONValue = .object([
      "id": .string("old"), "displayName": .string("legacy.bin"),
      "originalPath": .string(
        root.resolvingSymlinksInPath().appendingPathComponent("missing/legacy.bin").path),
      "deletedAt": .string("2026-01-01T00:00:00Z"), "unknown": .bool(true),
    ])
    try old.encoded().write(to: legacy.appendingPathComponent("meta.json"))
    let records = try trash.items()
    XCTAssertEqual(records.count, 1)
    XCTAssertEqual(records[0].metadata["unknown"], .bool(true))
    XCTAssertEqual(try Data(contentsOf: trash.restore(records[0])), Data("old".utf8))
    XCTAssertEqual(try trash.items().count, 0)
  }
  func testTrashRealCrashRecoveryEveryStep() throws {
    for restoring in [false, true] {
      for step in -1...1 {
        let folder = root.appendingPathComponent("case-\(restoring)-\(step)")
        let store = try BundleStore.create(at: folder.appendingPathComponent("test.kangaroo"))
        try store.save(
          directoryDocument(), assets: directoryTree.files, directories: directoryTree.directories)
        let before = try files(store.url)
        let trash = TrashStore(root: folder)
        if restoring { _ = try trash.trashAttachment("attachments/资料", bundle: store) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = [
          "--crash-trash", store.url.path, String(step), restoring ? "restore" : "delete",
        ]
        try process.run()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 73 else {
          throw BundleFailure("Trash checkpoint \(step), restoring=\(restoring): unexpected child status \(process.terminationStatus)")
        }
        try trash.recover()
        let recovered = try trash.items()
        guard recovered.count == (restoring ? 0 : 1) else {
          throw BundleFailure("Trash checkpoint \(step), restoring=\(restoring): recovered \(recovered.count) items")
        }
        if let item = recovered.first { try trash.restore(item) }
        XCTAssertEqual(
          try DocumentAssets.captureTree(directoryDocument().children, root: store.url),
          directoryTree)
        XCTAssertEqual(try files(store.url), before)
        XCTAssertEqual(
          FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("回收站/.native-recovery/transaction.json").path),
          false)
      }
    }
  }
  func testTrashExternalConflictRetainsRecovery() throws {
    let store = try make()
    let trash = TrashStore(root: root)
    let file = store.url.appendingPathComponent("attachments/a.bin")
    try Data("original".utf8).write(to: file)
    XCTAssertThrowsError(
      try trash.trashAttachment(
        "attachments/a.bin", bundle: store,
        afterStep: { step in
          if step == 0 {
            try Data("external".utf8).write(to: file)
            throw BundleFailure("injected")
          }
        }))
    XCTAssertThrowsError(try trash.recover())
    XCTAssertEqual(try Data(contentsOf: file), Data("external".utf8))
    XCTAssertEqual(
      try Data(contentsOf: root.appendingPathComponent("回收站/a.bin")), Data("original".utf8))
    XCTAssertEqual(
      FileManager.default.fileExists(
        atPath: root.appendingPathComponent("回收站/.native-recovery/transaction.json").path), true)
    try FileManager.default.removeItem(at: file)
    try trash.recover()
    XCTAssertEqual(try trash.items().count, 1)
  }
  func testTrashRejectsUnsafePathsAndPreservesForeignMetadata() throws {
    let store = try make()
    let trash = TrashStore(root: root)
    for path in ["manifest.json", "attachments/../document.json", "attachments", "attachments/"] {
      XCTAssertThrowsError(try trash.trashAttachment(path, bundle: store))
    }
    let file = store.url.appendingPathComponent("attachments/.hidden")
    try Data("hidden".utf8).write(to: file)
    let item = try trash.trashAttachment("attachments/.hidden", bundle: store)
    XCTAssertEqual(try Data(contentsOf: trash.restore(item)), Data("hidden".utf8))
    try FileManager.default.createSymbolicLink(
      at: store.url.appendingPathComponent("attachments/link"), withDestinationURL: file)
    XCTAssertThrowsError(try trash.trashAttachment("attachments/link", bundle: store))
    XCTAssertThrowsError(
      try trash.trashAttachment(
        "attachments/.hidden", bundle: store,
        afterStep: { step in
          if step == -1 { throw BundleFailure("before move") }
        }))
    XCTAssertEqual(try trash.items().count, 0)
    XCTAssertEqual(try Data(contentsOf: file), Data("hidden".utf8))
    let next = try trash.trashAttachment("attachments/.hidden", bundle: store)
    let meta = URL(fileURLWithPath: next.metadataPath)
    let originalMetadata = try Data(contentsOf: meta)
    XCTAssertThrowsError(
      try trash.restore(
        next,
        afterStep: { step in
          if step == 0 { try Data("foreign metadata".utf8).write(to: meta) }
        }))
    XCTAssertThrowsError(try trash.recover())
    XCTAssertEqual(try Data(contentsOf: meta), Data("foreign metadata".utf8))
    try originalMetadata.write(to: meta)
    try trash.recover()
    XCTAssertEqual(try trash.items().count, 0)
  }
}
