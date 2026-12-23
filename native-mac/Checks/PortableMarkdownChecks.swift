import Foundation
import KangarooCore

extension BundleStoreTests {
  func testPortableMarkdownExport() throws {
    let fm = FileManager.default
    let source = try make()
    let destination = root.appendingPathComponent("导出")
    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
    func write(_ path: String, data: Data) throws {
      let file = source.url.appendingPathComponent(path)
      try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: file)
    }
    func node(_ type: String, _ attrs: [String: JSONValue] = [:], _ children: [JSONValue] = []) -> JSONValue {
      .object(["type": .string(type), "attrs": .object(attrs), "content": .array(children)])
    }
    let onDisk = "attachments/目录/相同文件.pdf"
    let paper = Data(repeating: 0x43, count: 1_100_000)
    let image = "assets/图片 100% #1.png"
    let other = "attachments/另外/相同文件.pdf"
    let fresh = "attachments/临时 文件/内容.bin"
    let staged = AssetTree(files: [fresh: Data([1, 5, 9]), image: Data([7, 3]), "attachments/仅撤回.bin": Data([0])],
      directories: ["attachments/临时 文件", "attachments/临时 文件/空目录"])
    try write(onDisk, data: paper)
    try write(other, data: Data([8, 9, 10]))
    try write("attachments/未引用.txt", data: Data([0]))
    try write(image, data: Data([0xff]))
    let reference = DocumentAssets.encodedPath(onDisk) + "?page=3#section"
    let link = DocumentModel.settingMark(.text("[打开](\(reference))"), name: "link", attributes: .object(["href": .string(reference)]))
    let input = node("doc", [:], [
      node("heading", ["level": .number(1)], [.text("旅行 😀")]),
      node("paragraph", [:], [.text("最新编辑 "), link]),
      node("codeBlock", [:], [.text("[原样](attachments/不存在.txt)")]),
      node("image", ["alt": .string("照片"), "src": .string(DocumentAssets.encodedPath(image))]),
      node("image", ["alt": .string("在线照片"), "src": .string("https://example.invalid/photo.png")]),
      node("kangarooAttachment", ["href": .string("attachments/目录"), "label": .string("目录")]),
      node("kangarooPdf", ["href": .string(DocumentAssets.encodedPath(other)), "label": .string("合约"),
        "identity": .string("unsafe-id"), "title": .string("文件 [kangaroo-pdf-width=340]")]),
      node("kangarooAttachment", ["href": .string("attachments/临时 文件"), "label": .string("临时文件夹")])
    ])
    let before = try BundleDestination.inspect(source.url)
    let export = PortableMarkdown(source: source, document: input, title: "旅/行", staged: staged)
    let prior = destination.appendingPathComponent("旅_行 Markdown")
    try fm.createDirectory(at: prior, withIntermediateDirectories: false)
    try Data([4]).write(to: prior.appendingPathComponent("原文件"))
    let file = try export.write(in: destination)
    let folder = file.deletingLastPathComponent()
    XCTAssertEqual(folder.lastPathComponent, "旅_行 Markdown 2")
    XCTAssertEqual(file.lastPathComponent, "旅_行.md")
    XCTAssertEqual(try Data(contentsOf: prior.appendingPathComponent("原文件")), Data([4]))
    let text = try String(contentsOf: file, encoding: .utf8)
    XCTAssertEqual(text.contains("# 旅行 😀") && text.contains("最新编辑") && text.contains("[打开](\(reference))"), true)
    XCTAssertEqual(text.contains("[原样](attachments/不存在.txt)") && text.contains("https://example.invalid/photo.png"), true)
    XCTAssertEqual(text.contains("kangaroo-") || text.contains(root.path), false)
    XCTAssertEqual(text.contains(DocumentAssets.encodedPath(image)), true)
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(image)), Data([7, 3]))
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(onDisk)), paper)
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(other)), Data([8, 9, 10]))
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(fresh)), Data([1, 5, 9]))
    XCTAssertEqual(fm.fileExists(atPath: folder.appendingPathComponent("attachments/临时 文件/空目录").path), true)
    for path in ["attachments/未引用.txt", "attachments/仅撤回.bin", "document.json", "manifest.json"] {
      XCTAssertEqual(fm.fileExists(atPath: folder.appendingPathComponent(path).path), false)
    }
    XCTAssertEqual(try BundleDestination.inspect(source.url), before)
    XCTAssertEqual(source.originalDocument, .emptyDocument)
    let clean = try BundleDestination.inspect(destination)
    var calls = 0
    do {
      _ = try export.write(in: destination) {
        calls += 1
        if calls == 6 { throw CocoaError(.userCancelled) }
      }
      throw BundleFailure("Markdown export ignored cancellation")
    } catch let failure as CocoaError where failure.code == .userCancelled {}
    XCTAssertThrowsError(try export.write(in: source.url))
    let alias = root.appendingPathComponent("路径别名")
    try fm.createSymbolicLink(at: alias, withDestinationURL: source.url)
    XCTAssertThrowsError(try export.write(in: alias))
    let legacy = root.appendingPathComponent("旧包")
    let nested = legacy.appendingPathComponent("attachments")
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data("原文".utf8).write(to: legacy.appendingPathComponent("text.md"))
    let marker = legacy.appendingPathComponent("info.json")
    var synced = false
    XCTAssertThrowsError(try export.write(in: nested) {
      if !synced {
        try Data("{}".utf8).write(to: marker)
        synced = true
      }
    })
    XCTAssertEqual(synced, true)
    let unchanged = try BundleDestination.inspect(legacy)
    XCTAssertThrowsError(try export.write(in: nested))
    XCTAssertEqual(try BundleDestination.inspect(legacy), unchanged)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: nested.path), [])
    try fm.createSymbolicLink(at: source.url.appendingPathComponent("attachments/替身"),
      withDestinationURL: source.url.appendingPathComponent(other))
    for path in ["attachments/丢失.png", "attachments/替身", "attachments/%2e%2e/manifest.json", "/tmp/other", "file:///tmp/private"] {
      let bad = PortableMarkdown(source: source, document: node("doc", [:], [node("image", ["src": .string(path)])]),
        title: "失败", staged: staged)
      XCTAssertThrowsError(try bad.write(in: destination))
    }
    XCTAssertThrowsError(try PortableMarkdown(source: source, document: input, title: "不明确",
      staged: staged, blocked: [onDisk]).write(in: destination))
    XCTAssertEqual(try BundleDestination.inspect(destination), clean)

    let standalone = root.appendingPathComponent("文稿.md")
    let raw = Data("[阅读](guide%20book.txt?a=1#intro)\n\n[返回](%E6%96%87%E7%A8%BF.md#top)\n".utf8)
    try raw.write(to: standalone)
    try Data("参考".utf8).write(to: root.appendingPathComponent("guide book.txt"))
    let plain = try BundleStore.openMarkdown(standalone)
    let plainExport = PortableMarkdown(source: plain, document: plain.originalDocument, title: "新文稿", staged: .init())
    let file2 = try plainExport.write(in: destination)
    let markdown = try String(contentsOf: file2, encoding: .utf8)
    XCTAssertEqual(markdown.contains("[阅读](resources/guide%20book.txt?a=1#intro)"), true)
    XCTAssertEqual(markdown.contains("[返回](\(DocumentAssets.encodedPath("新文稿.md"))#top)"), true)
    XCTAssertEqual(try Data(contentsOf: file2.deletingLastPathComponent().appendingPathComponent("resources/guide book.txt")),
      Data("参考".utf8))
    XCTAssertEqual(try Data(contentsOf: standalone), raw)

    let sample = node("doc", [:], [node("kangarooAttachment", ["href": .string(DocumentAssets.encodedPath(onDisk))])])
    let modified = PortableMarkdown(source: source, document: sample, title: "同步冲突", staged: .init())
    var count = 0
    let stable = try BundleDestination.inspect(destination)
    XCTAssertThrowsError(try modified.write(in: destination) {
      count += 1
      if count == 5 { try Data([1]).write(to: source.url.appendingPathComponent(onDisk), options: .atomic) }
    })
    XCTAssertEqual(try Data(contentsOf: source.url.appendingPathComponent(onDisk)), Data([1]))
    XCTAssertEqual(try BundleDestination.inspect(destination), stable)
    try source.updateWorkspaceMetadata(reseedIdentity: true)
    XCTAssertThrowsError(try modified.write(in: destination))
    XCTAssertEqual(try BundleDestination.inspect(destination), stable)
    let long = PortableMarkdown(source: source, document: .emptyDocument, title: String(repeating: "中文🦘", count: 80),
      staged: .init())
    XCTAssertEqual(long.name.utf8.count <= 220 && !long.name.isEmpty, true)
    XCTAssertEqual(try String(contentsOf: long.write(in: destination), encoding: .utf8), "\n")
  }
}
