import Foundation
import KangarooCore

extension BundleStoreTests {
  func testPermanentTrashDeletionAndEmptyIncludeOrphans() throws {
    let store = try make()
    let trash = TrashStore(root: root)
    try store.save(
      directoryDocument(), assets: directoryTree.files, directories: directoryTree.directories)
    let before = try files(store.url)
    let item = try trash.trashAttachment("attachments/资料", bundle: store)
    try trash.permanentlyDelete([item])
    XCTAssertEqual(try trash.items().count, 0)
    XCTAssertEqual(
      FileManager.default.fileExists(atPath: item.metadata["payloadPath"].string), false)
    XCTAssertEqual(try files(store.url), before)
    let orphan = root.appendingPathComponent("回收站/orphan/empty")
    try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
    try Data("orphan".utf8).write(
      to: orphan.deletingLastPathComponent().appendingPathComponent(".hidden"))
    try Data("invalid metadata".utf8).write(
      to: root.appendingPathComponent("回收站/.meta/broken.json"))
    try trash.empty()
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("回收站").path)
        .sorted(), [".meta", ".native-recovery"])
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(
        atPath: root.appendingPathComponent("回收站/.meta").path), [])
    XCTAssertEqual(try files(store.url), before)
  }
  func testPermanentTrashCrashRecoveryEveryEntry() throws {
    for operation in ["delete", "empty"] {
      for step in -1..<7 {
        let folder = root.appendingPathComponent("\(operation)-\(step)")
        let store = try BundleStore.create(at: folder.appendingPathComponent("test.kangaroo"))
        try store.save(
          directoryDocument(), assets: directoryTree.files, directories: directoryTree.directories)
        let before = try files(store.url)
        let trash = TrashStore(root: folder)
        let item = try trash.trashAttachment("attachments/资料", bundle: store)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--crash-trash-removal", store.url.path, String(step), operation]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 73)
        try trash.recover()
        XCTAssertEqual(try trash.items().count, 0)
        XCTAssertEqual(
          FileManager.default.fileExists(atPath: item.metadata["payloadPath"].string), false)
        XCTAssertEqual(
          FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("回收站/.native-recovery/removal.json").path), false)
        XCTAssertEqual(try files(store.url), before)
      }
    }
  }
  func testPermanentTrashExternalChangeStopsRecovery() throws {
    let store = try make()
    let trash = TrashStore(root: root)
    try store.save(
      directoryDocument(), assets: directoryTree.files, directories: directoryTree.directories)
    let item = try trash.trashAttachment("attachments/资料", bundle: store)
    let foreign = URL(fileURLWithPath: item.metadata["payloadPath"].string).appendingPathComponent(
      "new.txt")
    XCTAssertThrowsError(
      try trash.permanentlyDelete(
        [item],
        afterStep: { step in
          if step == 0 {
            try Data("foreign".utf8).write(to: foreign)
            throw BundleFailure("injected")
          }
        }))
    XCTAssertThrowsError(try trash.recover())
    XCTAssertEqual(try Data(contentsOf: foreign), Data("foreign".utf8))
    try FileManager.default.removeItem(at: foreign)
    try trash.recover()
    XCTAssertEqual(try trash.items().count, 0)
    // Equal bytes in a replacement inode are not the originally approved file.
    try Data("same".utf8).write(to: store.url.appendingPathComponent("attachments/a.bin"))
    let replacement = try trash.trashAttachment("attachments/a.bin", bundle: store)
    let payload = URL(fileURLWithPath: replacement.metadata["payloadPath"].string)
    let keep = root.appendingPathComponent("original-inode")
    XCTAssertThrowsError(
      try trash.permanentlyDelete(
        [replacement],
        afterStep: { step in
          if step == -1 {
            try FileManager.default.moveItem(at: payload, to: keep)
            try Data("same".utf8).write(to: payload)
            throw BundleFailure("injected")
          }
        }))
    XCTAssertThrowsError(try trash.recover())
    XCTAssertEqual(try Data(contentsOf: payload), Data("same".utf8))
    try FileManager.default.removeItem(at: payload)
    try FileManager.default.moveItem(at: keep, to: payload)
    try trash.recover()
    XCTAssertEqual(try trash.items().count, 0)
  }
  func testTrashRetentionBoundariesUnknownDatesAndNever() throws {
    let store = try make()
    let trash = TrashStore(root: root)
    let now = ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z")!
    let cutoff = now.addingTimeInterval(-30 * 86400)
    func makeItem(_ name: String, date: String, modified: Date? = nil) throws -> TrashItem {
      try Data(name.utf8).write(to: store.url.appendingPathComponent("attachments/" + name))
      let item = try trash.trashAttachment("attachments/" + name, bundle: store)
      var meta = item.metadata
      meta["deletedAt"] = .string(date)
      try meta.encoded().write(to: URL(fileURLWithPath: item.metadataPath))
      if let modified {
        try FileManager.default.setAttributes(
          [.modificationDate: modified], ofItemAtPath: meta["payloadPath"].string)
      }
      return try trash.items().first { $0.id == item.id }!
    }
    let old = try makeItem("old.bin", date: "2026-10-31T23:59:59.999Z")
    let boundary = try makeItem("boundary.bin", date: "2026-11-01T00:00:00Z")
    let recent = try makeItem("recent.bin", date: "2026-11-01T00:00:00.001Z")
    let uncertain = try ["invalid", "", "1970-01-01T00:00:00Z", "2025-02-30T12:00:00Z",
      "2026-10-20T00:00:00Z trailing"].enumerated().map { index, date in
      try makeItem("uncertain-\(index).bin", date: date, modified: cutoff)
    }
    XCTAssertEqual(try trash.cleanup(retentionDays: 0, now: now), 0)
    XCTAssertEqual(try trash.cleanup(retentionDays: -1, now: now), 0)
    XCTAssertEqual(try trash.items().count, 3 + uncertain.count)
    XCTAssertEqual(try trash.cleanup(retentionDays: 30, now: now), 2)
    for item in [old, boundary] {
      XCTAssertEqual(FileManager.default.fileExists(atPath: item.metadataPath), false)
    }
    XCTAssertEqual(FileManager.default.fileExists(atPath: recent.metadataPath), true)
    XCTAssertEqual(try trash.items().count, 1 + uncertain.count)
    for item in uncertain {
      XCTAssertEqual(item.deletionDate, nil)
      let restored = try trash.restore(item)
      XCTAssertEqual(try Data(contentsOf: restored), Data(item.name.utf8))
    }
    XCTAssertEqual(TrashStore.retentionDays(nil), 30)
    XCTAssertEqual(TrashStore.retentionDays(-1), 30)
    for days in [0, 7, 30, 90, 180] { XCTAssertEqual(TrashStore.retentionDays(days), days) }
    // A stale selection cannot silently delete metadata another app updated.
    let stale = try makeItem("stale.bin", date: "2026-12-01T00:00:00Z")
    var changed = stale.metadata
    changed["unknown"] = .bool(true)
    try changed.encoded().write(to: URL(fileURLWithPath: stale.metadataPath))
    XCTAssertThrowsError(try trash.permanentlyDelete([stale]))
    XCTAssertEqual(
      FileManager.default.fileExists(atPath: stale.metadata["payloadPath"].string), true)
  }
}
