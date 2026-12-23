import Foundation
import KangarooCore

extension BundleStoreTests {
  func assetDocument(_ path: String = "attachments/报告 100%.pdf") -> JSONValue {
    .object([
      "type": .string("doc"),
      "content": .array([
        .object([
          "type": .string("kangarooPdf"),
          "attrs": .object([
            "href": .string(DocumentAssets.encodedPath(path)), "label": .string("报告"),
            "identity": .string("old-filesystem-id"), "id": .string("old-node"),
            "width": .number(560),
            "future": .bool(true),
          ]),
        ]), .paragraph("正文"),
      ]),
    ])
  }
  func testAssetSnapshotTransferPreservesReferencesAndMetadata() throws {
    let source = try make()
    let target = try BundleStore.create(at: root.appendingPathComponent("target.kangaroo"))
    let path = "attachments/报告 100%.pdf"
    let bytes = Data([0, 1, 255, 90])
    let doc = assetDocument(path)
    let snapshot = try DocumentAssets.capture(doc.children, root: source.url, staged: [path: bytes])
    XCTAssertEqual(snapshot, [path: bytes])
    let transfer = try DocumentAssets.transplant(
      doc.children + doc.children, bytes: snapshot, into: target.url, staged: [:], sameBundle: false
    )
    XCTAssertEqual(transfer.staged.count, 1)
    XCTAssertEqual(transfer.nodes[0]["attrs"]["href"], transfer.nodes[2]["attrs"]["href"])
    XCTAssertEqual(transfer.nodes[0]["attrs"]["future"], .bool(true))
    XCTAssertEqual(transfer.nodes[0]["attrs"]["identity"], .null)
    XCTAssertEqual(transfer.nodes[0]["attrs"]["id"] == doc.children[0]["attrs"]["id"], false)
    var next = doc
    next["content"] = .array(transfer.nodes)
    let newPath = transfer.staged.keys.first!
    XCTAssertEqual(
      FileManager.default.fileExists(atPath: target.url.appendingPathComponent(newPath).path), false
    )
    try target.save(next, assets: transfer.staged)
    XCTAssertEqual(try Data(contentsOf: target.url.appendingPathComponent(newPath)), bytes)
    XCTAssertEqual(try BundleStore(url: target.url).originalDocument, next)
    let same = try DocumentAssets.transplant(
      next.children, bytes: transfer.staged, into: target.url, staged: [:], sameBundle: true)
    XCTAssertEqual(same.nodes, next.children)
    XCTAssertEqual(same.staged.count, 0)
  }
  func testAssetFailuresRollbackAtEveryWrite() throws {
    let path = "attachments/报告 100%.pdf"
    let bytes = Data([0, 1, 255])
    for step in 0...3 {
      let store = try BundleStore.create(
        at: root.appendingPathComponent("rollback-\(step).kangaroo"))
      let before = try files(store.url)
      XCTAssertThrowsError(
        try store.save(
          assetDocument(path), assets: [path: bytes],
          afterWrite: { if $0 == step { throw BundleFailure("injected") } }))
      XCTAssertEqual(try files(store.url), before)
      XCTAssertEqual(
        FileManager.default.fileExists(atPath: store.url.appendingPathComponent(path).path), false)
      try store.save(assetDocument(path), assets: [path: bytes])
      XCTAssertNil(try BundleStore(url: store.url).warning)
    }
  }
  func testAssetConflictsAndUnsafePathsNeverWrite() throws {
    let store = try make()
    let emojiName = String(repeating: "👩🏽‍💻", count: 20) + ".png"
    let generated = try DocumentAssets.uniquePath(filename: emojiName, root: store.url, staged: [:])
    XCTAssertEqual(URL(fileURLWithPath: generated).lastPathComponent.utf8.count <= 255, true)
    let path = "attachments/报告 100%.pdf"
    let url = store.url.appendingPathComponent(path)
    try Data("external".utf8).write(to: url)
    let before = try files(store.url)
    XCTAssertThrowsError(try store.save(assetDocument(path), assets: [path: Data("new".utf8)]))
    XCTAssertEqual(try files(store.url), before)
    XCTAssertEqual(try Data(contentsOf: url), Data("external".utf8))
    for unsafe in [
      "../secret", "attachments/%2e%2e/secret", "file:///private/tmp/secret",
      "attachments/../../outside", "/absolute", "attachments/link/data",
    ] {
      if unsafe.contains("link") {
        try FileManager.default.createSymbolicLink(
          at: store.url.appendingPathComponent("attachments/link"), withDestinationURL: root)
      }
      var doc = assetDocument()
      var asset = doc.children[0]
      asset["attrs"]["href"] = .string(unsafe)
      doc.replace(at: [0], with: asset)
      XCTAssertThrowsError(try DocumentAssets.capture(doc.children, root: store.url))
    }
    XCTAssertThrowsError(
      try DocumentAssets.transplant(
        assetDocument().children, bytes: [:], into: store.url, staged: [:], sameBundle: false))
  }
  func testUnreferencedAssetsAreNotSavedAndRedoCanReuseFiles() throws {
    let store = try make()
    let path = "attachments/报告 100%.pdf"
    let bytes = Data([1, 2])
    let doc = assetDocument(path)
    try store.save(doc, assets: [path: bytes, "attachments/unused": Data([3])])
    XCTAssertEqual(
      FileManager.default.fileExists(
        atPath: store.url.appendingPathComponent("attachments/unused").path), false)
    try store.save(.emptyDocument)
    try store.save(doc, assets: [path: bytes])
    XCTAssertEqual(store.manifest["revision"].int, 3)
    XCTAssertEqual(try Data(contentsOf: store.url.appendingPathComponent(path)), bytes)
  }
  func testAssetCrashRecoveryAndExternalConflict() throws {
    for step in -1...3 {
      let store = try BundleStore.create(at: root.appendingPathComponent("crash-\(step).kangaroo"))
      let process = Process()
      process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
      process.arguments = ["--crash-assets", store.url.path, String(step)]
      try process.run()
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 73)
      let reopened = try BundleStore(url: store.url)
      XCTAssertNil(reopened.warning)
      if step == -1 {
        XCTAssertEqual(reopened.originalDocument, .emptyDocument)
      } else {
        XCTAssertEqual(reopened.originalDocument, assetDocument())
        XCTAssertEqual(
          try Data(contentsOf: store.url.appendingPathComponent("attachments/报告 100%.pdf")),
          Data([0, 1, 255]))
      }
    }
    let store = try make()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = ["--crash-assets", store.url.path, "0"]
    try process.run()
    process.waitUntilExit()
    let path = store.url.appendingPathComponent("attachments/报告 100%.pdf")
    try Data("external".utf8).write(to: path)
    let before = try files(store.url)
    XCTAssertThrowsError(try BundleStore(url: store.url))
    XCTAssertEqual(try files(store.url), before)
    XCTAssertEqual(try Data(contentsOf: path), Data("external".utf8))
  }
}
