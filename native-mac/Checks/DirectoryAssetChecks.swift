import Foundation
import KangarooCore

extension BundleStoreTests {
  var directoryTree: AssetTree {
    AssetTree(
      files: [
        "attachments/资料/a.bin": Data([0, 255, 10]), "attachments/资料/子目录/中文.txt": Data("内容".utf8),
      ],
      directories: [
        "attachments/资料", "attachments/资料/空目录", "attachments/资料/子目录", "attachments/资料/子目录/空白",
      ])
  }
  func directoryDocument() -> JSONValue {
    var doc = assetDocument("attachments/资料")
    var folder = doc.children[0]
    folder["type"] = .string("kangarooAttachment")
    doc.replace(at: [0], with: folder)
    return doc
  }
  func testDirectorySnapshotIncludesEmptyFoldersAndVerifiesSource() throws {
    let source = root.appendingPathComponent("原始 文件夹")
    try FileManager.default.createDirectory(
      at: source.appendingPathComponent("空/子"), withIntermediateDirectories: true)
    try Data([0, 1, 255]).write(to: source.appendingPathComponent("数据.bin"))
    let tree = try AssetTree.read(source, as: "attachments/原始")
    XCTAssertEqual(tree.files, ["attachments/原始/数据.bin": Data([0, 1, 255])])
    XCTAssertEqual(tree.directories, ["attachments/原始", "attachments/原始/空", "attachments/原始/空/子"])
    XCTAssertThrowsError(
      try AssetTree.read(
        source, as: "attachments/原始",
        checkpoint: { phase in
          if phase == "verify" { try Data([3]).write(to: source.appendingPathComponent("数据.bin")) }
        }))
    let outside = root.appendingPathComponent("outside")
    try Data([7]).write(to: outside)
    try FileManager.default.createSymbolicLink(
      at: source.appendingPathComponent("链接"), withDestinationURL: outside)
    XCTAssertThrowsError(try AssetTree.read(source, as: "attachments/原始"))
    XCTAssertThrowsError(
      try AssetTree(files: ["attachments/a": Data()], directories: ["attachments/a/child"])
        .validate())
    XCTAssertThrowsError(try AssetTree(directories: ["attachments/../outside"]).validate())
    try checkLargeFileSnapshots()
  }

  private func checkLargeFileSnapshots() throws {
    let folder = root.appendingPathComponent("大附件")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let source = folder.appendingPathComponent("稀疏.bin")
    let size = 17 * 1024 * 1024 + 7, marker = 8 * 1024 * 1024 + 1
    try Data([42]).write(to: source)
    let writer = try FileHandle(forWritingTo: source)
    defer { try? writer.close() }
    try writer.seek(toOffset: UInt64(marker))
    try writer.write(contentsOf: Data([255]))
    try writer.truncate(atOffset: UInt64(size))
    var chunks = 0
    XCTAssertThrowsError(try AssetTree.read(source, as: "attachments/大") { phase in
      if phase == "chunk" {
        chunks += 1
        if chunks == 2 { throw CocoaError(.userCancelled) }
      }
    })
    XCTAssertEqual(chunks, 2)
    var mapped = 0
    let standalone = try AssetTree.read(source, as: "attachments/大") { if $0 == "map" { mapped += 1 } }
    let directory = try AssetTree.read(folder, as: "attachments/目录") { if $0 == "map" { mapped += 1 } }
    XCTAssertEqual(mapped, 2)
    XCTAssertThrowsError(try AssetTree.read(source, as: "attachments/大") { phase in
      if phase == "chunk" { try writer.truncate(atOffset: 0) }
    })
    try writer.truncate(atOffset: UInt64(size))
    XCTAssertThrowsError(try AssetTree.read(source, as: "attachments/大") { phase in
      if phase == "map" { try Data([3]).write(to: source, options: .atomic) }
    })
    try FileManager.default.removeItem(at: source)
    let bytes = standalone.files["attachments/大"]
    XCTAssertEqual(bytes?.count, size)
    XCTAssertEqual(bytes?.first, 42)
    XCTAssertEqual(bytes?[marker - 1], 0)
    XCTAssertEqual(bytes?[marker], 255)
    XCTAssertEqual(bytes?.last, 0)
    XCTAssertEqual(bytes, directory.files["attachments/目录/稀疏.bin"])
    if var editable = bytes {
      editable[marker] = 1
      XCTAssertEqual(editable[marker], 1)
      XCTAssertEqual(standalone.files["attachments/大"]?[marker], 255)
    }
  }
  func testDirectorySaveAndSaveAsPreserveTreeAndIdentity() throws {
    let store = try make()
    let tree = directoryTree
    let document = directoryDocument()
    let identity = store.manifest["documentId"]
    try store.save(document, assets: tree.files, directories: tree.directories)
    XCTAssertEqual(try DocumentAssets.captureTree(document.children, root: store.url), tree)
    XCTAssertEqual(try BundleStore(url: store.url).originalDocument, document)
    XCTAssertEqual(store.manifest["documentId"], identity)
    let target = root.appendingPathComponent("副本.kangaroo")
    let copy = try store.saveAs(
      document, to: target, assets: tree.files, directories: tree.directories)
    XCTAssertEqual(
      try DocumentAssets.captureTree(copy.originalDocument.children, root: copy.url), tree)
    XCTAssertEqual(copy.manifest["documentId"] == identity, false)
    let unsaved = try BundleStore.create(at: root.appendingPathComponent("未保存.kangaroo"))
    let first = try unsaved.saveAs(
      document, to: root.appendingPathComponent("首次.kangaroo"), assets: tree.files,
      directories: tree.directories)
    XCTAssertEqual(
      try DocumentAssets.captureTree(first.originalDocument.children, root: first.url), tree)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(
        atPath: unsaved.url.appendingPathComponent("attachments").path), [])
  }
  func testEmptyDirectoryOnlySaveCreatesMissingAttachmentRoot() throws {
    let store = try make()
    try FileManager.default.removeItem(at: store.url.appendingPathComponent("attachments"))
    let document = directoryDocument()
    let directories: Set<String> = ["attachments/资料", "attachments/资料/空白"]
    try store.save(document, directories: directories)
    XCTAssertEqual(
      try DocumentAssets.captureTree(document.children, root: store.url),
      AssetTree(directories: directories))
    XCTAssertEqual(try BundleStore(url: store.url).originalDocument, document)
    let copy = try store.saveAs(document, to: root.appendingPathComponent("empty-copy.kangaroo"))
    XCTAssertEqual(
      try DocumentAssets.captureTree(copy.originalDocument.children, root: copy.url),
      AssetTree(directories: directories))
  }
  func testDirectoryClipboardKeepsNestedReferencesAndSnapshots() throws {
    let source = try make()
    let target = try BundleStore.create(at: root.appendingPathComponent("target.kangaroo"))
    let tree = directoryTree
    var document = directoryDocument()
    let file = assetDocument("attachments/资料/子目录/中文.txt").children[0]
    document["content"] = .array([file] + document.children)
    let snapshot = try DocumentAssets.captureTree(document.children, root: source.url, staged: tree)
    let transfer = try DocumentAssets.transplantTree(
      document.children, snapshot: snapshot, into: target.url, staged: AssetTree(),
      sameBundle: false)
    let folderPath = try DocumentAssets.relativePath(transfer.nodes[1]["attrs"]["href"].string)!
    let filePath = try DocumentAssets.relativePath(transfer.nodes[0]["attrs"]["href"].string)!
    XCTAssertEqual(filePath, folderPath + "/子目录/中文.txt")
    XCTAssertEqual(transfer.staged.files.count, 2)
    XCTAssertEqual(transfer.staged.directories.count, 4)
    XCTAssertEqual(transfer.nodes[1]["attrs"]["future"], .bool(true))
    XCTAssertEqual(transfer.nodes[1]["attrs"]["id"] == document.children[1]["attrs"]["id"], false)
    var copied = document
    copied["content"] = .array(transfer.nodes)
    try target.save(copied, assets: transfer.staged.files, directories: transfer.staged.directories)
    let same = try DocumentAssets.transplantTree(
      copied.children, snapshot: transfer.staged, into: target.url, staged: AssetTree(),
      sameBundle: true)
    XCTAssertEqual(same.nodes, copied.children)
    XCTAssertEqual(same.staged, AssetTree())
    try Data([99]).write(to: target.url.appendingPathComponent(filePath))
    let preserved = try DocumentAssets.transplantTree(
      copied.children, snapshot: transfer.staged, into: target.url, staged: AssetTree(),
      sameBundle: true)
    XCTAssertEqual(preserved.nodes == copied.children, false)
    XCTAssertEqual(preserved.staged.files.values.contains(Data("内容".utf8)), true)
    XCTAssertEqual(try Data(contentsOf: target.url.appendingPathComponent(filePath)), Data([99]))
  }
  func testDirectoryFailureRollbackEveryStep() throws {
    let tree = directoryTree
    for step in 0..<9 {
      let store = try BundleStore.create(
        at: root.appendingPathComponent("failure-\(step).kangaroo"))
      let before = try files(store.url)
      XCTAssertThrowsError(
        try store.save(
          directoryDocument(), assets: tree.files, directories: tree.directories,
          afterWrite: { if $0 == step { throw BundleFailure("injected") } }))
      XCTAssertEqual(try files(store.url), before)
      XCTAssertEqual(
        try FileManager.default.contentsOfDirectory(
          atPath: store.url.appendingPathComponent("attachments").path), [])
      try store.save(directoryDocument(), assets: tree.files, directories: tree.directories)
      XCTAssertEqual(
        try DocumentAssets.captureTree(directoryDocument().children, root: store.url), tree)
    }
  }
  func testDirectoryCrashRecoveryEveryStep() throws {
    for step in -1..<9 {
      let store = try BundleStore.create(at: root.appendingPathComponent("crash-\(step).kangaroo"))
      let process = Process()
      process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
      process.arguments = ["--crash-directory-assets", store.url.path, String(step)]
      try process.run()
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 73)
      let reopened = try BundleStore(url: store.url)
      XCTAssertEqual(reopened.originalDocument, step == -1 ? .emptyDocument : directoryDocument())
      if step >= 0 {
        XCTAssertEqual(
          try DocumentAssets.captureTree(reopened.originalDocument.children, root: reopened.url),
          directoryTree)
      }
    }
  }
  func testDirectoryExternalConflictPreservesForeignFiles() throws {
    let store = try make()
    let before = try files(store.url)
    let tree = directoryTree
    let foreign = store.url.appendingPathComponent("attachments/资料/foreign.txt")
    XCTAssertThrowsError(
      try store.save(
        directoryDocument(), assets: tree.files, directories: tree.directories,
        afterWrite: { index in
          if index == 0 {
            try Data("foreign".utf8).write(to: foreign)
            throw BundleFailure("injected")
          }
        }))
    XCTAssertEqual(try files(store.url), before)
    XCTAssertEqual(try Data(contentsOf: foreign), Data("foreign".utf8))
    XCTAssertThrowsError(try BundleStore(url: store.url))
    XCTAssertEqual(try Data(contentsOf: foreign), Data("foreign".utf8))
  }
}
