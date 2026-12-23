import Foundation
import KangarooCore

extension BundleStoreTests {
  func renamedDirectoryDocument(_ document: JSONValue, root: URL) throws -> JSONValue {
    try AttachmentReferences.rename(
      document, root: root,
      from: root.appendingPathComponent("attachments/资料"),
      to: root.appendingPathComponent("attachments/新名字"), directory: true)
  }
  func testAttachmentRenamePreservesDirectoriesIdentityAndReferences() throws {
    let store = try make()
    let tree = directoryTree
    var document = directoryDocument()
    var link = JSONValue.text(
      EditableLinks.compose(label: "自定义说明", href: "attachments/资料/子目录/中文.txt", title: "标题"))
    link["marks"] = .array([
      .object([
        "type": .string("link"),
        "attrs": .object([
          "href": .string(DocumentAssets.encodedPath("attachments/资料/子目录/中文.txt")),
          "title": .string("标题"), "future": .bool(true),
        ]),
      ]), .object(["type": .string("bold")]),
    ])
    document["content"] = .array(
      document.children + [.object(["type": .string("paragraph"), "content": .array([link])])])
    try store.save(document, assets: tree.files, directories: tree.directories)
    let next = try renamedDirectoryDocument(document, root: store.url)
    let action = try AttachmentRename.prepare(
      from: "attachments/资料", to: "attachments/新名字", in: store.url)
    let beforeAttrs = try FileManager.default.attributesOfItem(
      atPath: store.url.appendingPathComponent("attachments/资料").path)
    try store.save(next, renaming: action)
    XCTAssertEqual(
      try DocumentAssets.captureTree(next.children, root: store.url),
      tree.remapped(from: "attachments/资料", to: "attachments/新名字"))
    XCTAssertEqual(next.children[0]["attrs"]["id"], document.children[0]["attrs"]["id"])
    XCTAssertEqual(next.children[0]["attrs"]["future"], .bool(true))
    XCTAssertEqual(next.children[0]["attrs"]["label"], .string("新名字"))
    XCTAssertEqual(next.children[2].children[0]["marks"].array[0]["attrs"]["future"], .bool(true))
    XCTAssertEqual(next.children[2].children[0]["text"].string.contains("自定义说明"), true)
    XCTAssertEqual(
      next.children[2].children[0]["text"].string.contains("%E6%96%B0%E5%90%8D%E5%AD%97"), true)
    let afterAttrs = try FileManager.default.attributesOfItem(
      atPath: store.url.appendingPathComponent("attachments/新名字").path)
    XCTAssertEqual(
      (beforeAttrs[.systemFileNumber] as? NSNumber), (afterAttrs[.systemFileNumber] as? NSNumber))
    XCTAssertEqual(try BundleStore(url: store.url).originalDocument, next)
    try store.save(
      document,
      renaming: AttachmentRename.prepare(
        from: "attachments/新名字", to: "attachments/资料", in: store.url))
    XCTAssertEqual(try DocumentAssets.captureTree(document.children, root: store.url), tree)
  }
  func testAttachmentRenameFailureRollsBackEveryStep() throws {
    for step in 0..<4 {
      let store = try BundleStore.create(at: root.appendingPathComponent("step-\(step).kangaroo"))
      let tree = directoryTree
      try store.save(directoryDocument(), assets: tree.files, directories: tree.directories)
      let next = try renamedDirectoryDocument(store.originalDocument, root: store.url)
      XCTAssertThrowsError(
        try store.save(
          next,
          renaming: AttachmentRename.prepare(
            from: "attachments/资料", to: "attachments/新名字", in: store.url),
          afterWrite: { if $0 == step { throw BundleFailure("injected") } }))
      XCTAssertEqual(try BundleStore(url: store.url).originalDocument, directoryDocument())
      XCTAssertEqual(
        try DocumentAssets.captureTree(directoryDocument().children, root: store.url), tree)
      // Recovery directory itself may remain, but all managed bytes and paths must match.
      XCTAssertEqual(
        try Data(contentsOf: store.url.appendingPathComponent("document.json")),
        try directoryDocument().encoded())
      XCTAssertEqual(
        FileManager.default.fileExists(
          atPath: store.url.appendingPathComponent("attachments/新名字").path), false)
    }
  }
  func testAttachmentRenameCrashRecoveryEveryStep() throws {
    for step in -1..<4 {
      let store = try BundleStore.create(at: root.appendingPathComponent("step-\(step).kangaroo"))
      let tree = directoryTree
      try store.save(directoryDocument(), assets: tree.files, directories: tree.directories)
      let task = Process()
      task.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
      task.arguments = ["--crash-rename", store.url.path, String(step)]
      try task.run()
      task.waitUntilExit()
      XCTAssertEqual(task.terminationStatus, 73)
      let reopened = try BundleStore(url: store.url)
      let expected =
        step == -1
        ? directoryDocument() : try renamedDirectoryDocument(directoryDocument(), root: store.url)
      XCTAssertEqual(reopened.originalDocument, expected)
      XCTAssertEqual(
        try DocumentAssets.captureTree(expected.children, root: store.url),
        step == -1 ? tree : tree.remapped(from: "attachments/资料", to: "attachments/新名字"))
    }
  }
  func testAttachmentRenameRejectsConflictsAndUnsafePaths() throws {
    let store = try make()
    let tree = directoryTree
    try store.save(directoryDocument(), assets: tree.files, directories: tree.directories)
    for name in ["", "..", "a/b", "a\\b", "bad\0name"] {
      XCTAssertThrowsError(try AttachmentRename.destination(for: "attachments/资料", name: name))
    }
    XCTAssertThrowsError(
      try AttachmentRename.prepare(from: "document.json", to: "else.json", in: store.url))
    XCTAssertThrowsError(
      try AttachmentRename.prepare(from: "attachments/资料", to: "attachments/else/资料", in: store.url)
    )
    let action = try AttachmentRename.prepare(
      from: "attachments/资料", to: "attachments/新名字", in: store.url)
    let foreign = store.url.appendingPathComponent("attachments/新名字")
    try Data([9]).write(to: foreign)
    XCTAssertThrowsError(
      try store.save(
        renamedDirectoryDocument(store.originalDocument, root: store.url), renaming: action))
    XCTAssertEqual(try Data(contentsOf: foreign), Data([9]))
    try FileManager.default.removeItem(at: foreign)
    XCTAssertThrowsError(
      try store.save(
        renamedDirectoryDocument(store.originalDocument, root: store.url), renaming: action,
        afterWrite: { index in
          if index == 0 {
            try Data([3]).write(to: foreign.appendingPathComponent("external.bin"))
            throw BundleFailure("injected")
          }
        }))
    XCTAssertEqual(try Data(contentsOf: foreign.appendingPathComponent("external.bin")), Data([3]))
    XCTAssertThrowsError(try BundleStore(url: store.url))
  }
}
