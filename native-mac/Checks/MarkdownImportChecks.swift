import Foundation
import KangarooCore

func runMarkdownCases(input: URL, output: URL) throws {
  let cases = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: input)).array
  let results = cases.map { item -> JSONValue in
    do {
      let document = try MarkdownImport.parse(item["markdown"].string)
      return .object(["document": document, "markdown": .string(try Markdown.render(document))])
    } catch { return .object(["error": .string(error.localizedDescription)]) }
  }
  try JSONValue.array(results).encoded().write(to: output)
}

extension BundleStoreTests {
  func testMarkdownImportLinksMathAndLiteralCode() throws {
    let source =
      "# 中文\n\n[label](https://example.com \"T\")\n\n`$literal$` and $x+1$\n\n- [ ] ## heading\n\n| A | B |\n| --- | ---: |\n| x | y |"
    let document = try MarkdownImport.parse(source)
    XCTAssertEqual(
      document.children[1].children[0]["text"].string, "[label](https://example.com \"T\")")
    XCTAssertEqual(document.children[2].children[0]["text"].string, "$literal$")
    XCTAssertEqual(document.children[2].children.last?.type, "kangarooInlineMath")
    XCTAssertEqual(document.children[3].children[0]["attrs"]["headingLevel"].int, 2)
    let projection = try Markdown.render(document)
    XCTAssertEqual(projection.contains("[label](https://example.com \"T\")"), true)
    XCTAssertEqual(projection.contains("- [ ] ## heading"), true)
    XCTAssertEqual(projection.contains("---:"), true)
    XCTAssertEqual(try MarkdownImport.parse(projection).children[1], document.children[1])
    let link = MarkdownLinkSource("[a\\]b](attachments/a%20b.pdf \"title\")")!
    XCTAssertEqual(link.href, "attachments/a%20b.pdf")
    XCTAssertEqual(link.retarget("attachments/new.pdf"), "[a\\]b](attachments/new.pdf \"title\")")
    XCTAssertEqual(
      try DocumentAssets.relativePath("attachments/a%23b.png?size=1#part"), "attachments/a#b.png")
    let nodes = try DocumentAssets.map([document.children[1]]) { _ in "attachments/new.pdf" }
    XCTAssertEqual(nodes[0], document.children[1])  // Remote link untouched.
    let local = try MarkdownImport.parse("[r](attachments/a.pdf \"title\")")
    let moved = try DocumentAssets.map(local.children) { _ in "attachments/b.pdf" }
    XCTAssertEqual(moved[0].children[0]["text"].string, "[r](attachments/b.pdf \"title\")")
    XCTAssertEqual(
      moved[0].children[0]["marks"].array[0]["attrs"]["href"].string, "attachments/b.pdf")
  }
  func testTypedOrderedListProjectionAndRecovery() throws {
    let document = try MarkdownImport.parse("ZY. initial\nZZ. middle\nZY. after end")
    let projection = try Markdown.render(document)
    XCTAssertEqual(projection.trimmingCharacters(in: .newlines), "ZY. initial\nZZ. middle\nAAA. after end")
    XCTAssertEqual(try MarkdownImport.parse(projection), document)
    var legacy = document.children[0]
    legacy["attrs"]["start"] = .string("26")
    XCTAssertEqual(try Markdown.render(legacy), "Z. initial\nAA. middle\nAB. after end")
    for start in [3, 703, 1_000] {
      legacy["attrs"]["start"] = .number(Decimal(start))
      let html = try Markdown.render(legacy)
      XCTAssertEqual(html.hasPrefix("<ol "), true)
      XCTAssertEqual(try MarkdownImport.parse(html).children.first, legacy)
    }
    XCTAssertEqual(OrderedListMarker.label(start: 3_999, index: 1, style: "I", forDisplay: true), "4000.")
    XCTAssertEqual(OrderedListMarker.label(start: 3_999, index: 1, style: "I"), "MMMM.")
    let source = "a. first\ncontinued\nb. second"
    let wrapped = try MarkdownImport.parse(source)
    XCTAssertEqual(try Markdown.render(wrapped).trimmingCharacters(in: .newlines), "a. first  \ncontinued\nb. second")
    XCTAssertEqual(try MarkdownImport.parse(Markdown.render(wrapped)), wrapped)
    let indented = try MarkdownImport.parse("A. First line\n   continued\n\n   Another paragraph\n\nB. Second text")
    let safe = try Markdown.render(indented)
    XCTAssertEqual(safe.contains("First line  \n   continued"), true)
    XCTAssertEqual(try MarkdownImport.parse(safe), indented)
    XCTAssertEqual(try Markdown.render(indented, style: .v3TodoDocument).contains("First line  \n continued"), true)
    let abbreviation = try MarkdownImport.parse("Ab. Mixed-case abbreviation\nand next line.")
    XCTAssertEqual(try Markdown.render(abbreviation, style: .v3TodoDocument), "1. Mixed-case abbreviation  \nand next line.\n\n")
    let underIndented = try MarkdownImport.parse("a. line\n 字符")
    XCTAssertEqual(DocumentModel.plainText(underIndented.children).contains("字符"), true)
    let empty = try MarkdownImport.parse("a. \nb. visible")
    XCTAssertEqual(empty.children[0].children[0].children, [.paragraph()])
    let irregular = try MarkdownImport.parse("A. Outer\n    i. First child\n   ii. Less indentation\nB. Second")
    let texts = DocumentModel.plainText(irregular.children)
    for text in ["Outer", "First child", "Less indentation", "Second"] {
      XCTAssertEqual(texts.contains(text), true)
    }
  }
  func testMarkdownFileImportCopiesResourcesAndPreservesSource() throws {
    let fm = FileManager.default
    let folder = root.appendingPathComponent("markdown")
    try fm.createDirectory(
      at: folder.appendingPathComponent("images"), withIntermediateDirectories: true)
    let image = Data([0, 1, 255, 13])
    try image.write(to: folder.appendingPathComponent("images/中文.png"))
    try Data("document".utf8).write(to: folder.appendingPathComponent("report.pdf"))
    let source = folder.appendingPathComponent("笔记.md")
    let text = "# 保留标题\n\n![中文](images/%E4%B8%AD%E6%96%87.png)\n\n[报告](report.pdf \"说明\")\n\n$y$"
    try Data(text.utf8).write(to: source)
    let store = try LegacyImport.importDocument(from: source)
    XCTAssertEqual(store.url.lastPathComponent, "笔记.kangaroo")
    XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), text)
    XCTAssertEqual(store.originalDocument.children[0].children[0]["text"].string, "保留标题")
    XCTAssertNil(store.warning)
    XCTAssertEqual(
      try Data(contentsOf: store.url.appendingPathComponent("attachments/images/中文.png")), image)
    let link = store.originalDocument.children[2].children[0]
    XCTAssertEqual(link["marks"].array[0]["attrs"]["href"].string, "attachments/report.pdf")
    XCTAssertEqual(link["text"].string, "[报告](attachments/report.pdf \"说明\")")
    XCTAssertEqual(
      try String(
        contentsOf: store.url.appendingPathComponent("import-source/text.md"), encoding: .utf8),
      text)
    var doc = store.originalDocument
    doc["content"] = .array(doc.children + [.paragraph("编辑")])
    try store.save(doc)
    XCTAssertEqual(try BundleStore(url: store.url).originalDocument, doc)
    XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), text)
  }
  func testTextBundleImportPreservesRichMetadataAndAllResources() throws {
    let fm = FileManager.default
    let source = root.appendingPathComponent("资料.textbundle")
    try fm.createDirectory(
      at: source.appendingPathComponent("assets/folder/empty"), withIntermediateDirectories: true)
    try Data("nested".utf8).write(to: source.appendingPathComponent("assets/folder/note.txt"))
    try Data([1, 2, 3]).write(to: source.appendingPathComponent("assets/photo.png"))
    try fm.createDirectory(
      at: source.appendingPathComponent("images"), withIntermediateDirectories: true)
    try Data([9, 8, 7]).write(to: source.appendingPathComponent("images/photo.png"))
    try Data("orphan".utf8).write(to: source.appendingPathComponent("orphan.bin"))
    try Data("{\"version\":2,\"custom\":true}".utf8).write(
      to: source.appendingPathComponent("info.json"))
    try Data("# lossy projection".utf8).write(to: source.appendingPathComponent("text.md"))
    var doc = try MarkdownImport.parse(
      "# Rich\n\n- [ ] ## task\n\n![photo](assets/photo.png)\n\n[folder](assets/folder)")
    doc["futureRoot"] = .bool(true)
    var tasks = doc.children[1]
    tasks["content"] = .array(
      tasks.children.map { task in
        var task = task
        task["attrs"]["calendar"] = .object([
          "startDate": .string("2026-12-01"), "future": .bool(true),
        ])
        return task
      })
    doc.replace(at: [1], with: tasks)
    try doc.encoded().write(to: source.appendingPathComponent("document.json"))
    let before = try importSnapshot(source)
    let store = try LegacyImport.importDocument(from: source)
    XCTAssertEqual(try importSnapshot(source), before)
    XCTAssertEqual(store.originalDocument["futureRoot"], .bool(true))
    XCTAssertEqual(store.originalDocument.children[1], tasks)
    XCTAssertEqual(
      try Data(contentsOf: store.url.appendingPathComponent("attachments/folder/note.txt")),
      Data("nested".utf8))
    XCTAssertEqual(
      fm.fileExists(atPath: store.url.appendingPathComponent("attachments/folder/empty").path), true
    )
    XCTAssertEqual(
      try Data(contentsOf: store.url.appendingPathComponent("attachments/orphan.bin")),
      Data("orphan".utf8))
    XCTAssertEqual(store.manifest["protectedAttachments"].array.contains(.string("folder")), true)
    XCTAssertEqual(
      store.manifest["protectedAttachments"].array.contains(.string("orphan.bin")), true)
    let image = store.originalDocument.children.first { $0.type == "image" }!
    XCTAssertEqual(image["attrs"]["src"].string, "attachments/images/photo.png")
    XCTAssertEqual(
      try Data(contentsOf: store.url.appendingPathComponent("attachments/images/photo.png")),
      Data([1, 2, 3]))
    XCTAssertEqual(
      try Data(contentsOf: store.url.appendingPathComponent("attachments/images/photo-01.png")),
      Data([9, 8, 7]))
    XCTAssertEqual(
      try LegacyImport.importDocument(from: source).url.lastPathComponent, "资料-01.kangaroo")
  }
  func testLegacyImportFailureNeverPublishesOrModifiesSource() throws {
    let fm = FileManager.default
    let source = root.appendingPathComponent("old.textbundle")
    try fm.createDirectory(
      at: source.appendingPathComponent("assets"), withIntermediateDirectories: true)
    try Data("# Original\n\n![x](assets/x.png)".utf8).write(
      to: source.appendingPathComponent("text.md"))
    let target = root.appendingPathComponent("copy.kangaroo")
    XCTAssertThrowsError(try LegacyImport.importDocument(from: source, to: target))
    XCTAssertEqual(fm.fileExists(atPath: target.path), false)
    try Data([1, 2]).write(to: source.appendingPathComponent("assets/x.png"))
    let before = try importSnapshot(source)
    XCTAssertThrowsError(
      try LegacyImport.importDocument(
        from: source, to: target,
        checkpoint: { point in
          if point == "copied" { throw BundleFailure("injected failure") }
        }))
    XCTAssertEqual(try importSnapshot(source), before)
    XCTAssertEqual(fm.fileExists(atPath: target.path), false)
    XCTAssertThrowsError(
      try LegacyImport.importDocument(
        from: source, to: target,
        checkpoint: { point in
          if point == "publish" {
            try Data([9]).write(to: source.appendingPathComponent("assets/x.png"))
          }
        }))
    XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("assets/x.png")), Data([9]))
    XCTAssertEqual(fm.fileExists(atPath: target.path), false)
    XCTAssertEqual(
      try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".kangaroo-import-") },
      false)
    try Data("broken json".utf8).write(to: source.appendingPathComponent("document.json"))
    XCTAssertThrowsError(try LegacyImport.importDocument(from: source, to: target))
    XCTAssertEqual(
      try String(contentsOf: source.appendingPathComponent("document.json"), encoding: .utf8),
      "broken json")
  }
  func testLegacyImportRejectsSymlinksAndDestinationRaces() throws {
    let fm = FileManager.default
    let source = root.appendingPathComponent("import.md")
    try Data("![outside](../outside.png)".utf8).write(to: source)
    let target = root.appendingPathComponent("copy.kangaroo")
    XCTAssertThrowsError(try LegacyImport.importDocument(from: source, to: target))
    try Data("![link](link.png)".utf8).write(to: source)
    try fm.createSymbolicLink(
      atPath: root.appendingPathComponent("link.png").path, withDestinationPath: source.path)
    XCTAssertThrowsError(try LegacyImport.importDocument(from: source, to: target))
    try fm.createDirectory(
      at: root.appendingPathComponent("folder"), withIntermediateDirectories: true)
    try Data("[folder](folder)".utf8).write(to: source)
    XCTAssertThrowsError(
      try LegacyImport.importDocument(
        from: source, to: root.appendingPathComponent("folder/copy.kangaroo")))
    try Data("# Safe".utf8).write(to: source)
    XCTAssertThrowsError(
      try LegacyImport.importDocument(
        from: source, to: target,
        checkpoint: { point in
          if point == "publish" {
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            try Data("external".utf8).write(to: target.appendingPathComponent("keep"))
          }
        }))
    XCTAssertEqual(
      try String(contentsOf: target.appendingPathComponent("keep"), encoding: .utf8), "external")
  }
}

private func importSnapshot(_ root: URL) throws -> [String: Data] {
  var result: [String: Data] = [:]
  func walk(_ folder: URL) throws {
    for url in try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: [.isDirectoryKey])
    {
      let relative = String(url.path.dropFirst(root.path.count + 1))
      if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
        result[relative + "/"] = Data()
        try walk(url)
      } else {
        result[relative] = try Data(contentsOf: url)
      }
    }
  }
  try walk(root)
  return result
}

extension BundleStoreTests {
  func testLegacyMarkdownBundleAndDatabaseGuards() throws {
    let fm = FileManager.default
    let source = root.appendingPathComponent("nested/旧文档.kangaroo")
    try fm.createDirectory(at: source, withIntermediateDirectories: true)
    try Data("# 旧文档\n\n中文 👩🏽‍💻".utf8).write(to: source.appendingPathComponent("text.markdown"))
    XCTAssertEqual(LegacyImport.requiresImport(source), true)
    let original = try importSnapshot(source)
    let store = try LegacyImport.importDocument(from: source)
    XCTAssertEqual(store.url.lastPathComponent, "旧文档-imported.kangaroo")
    XCTAssertEqual(try importSnapshot(source), original)
    try Data("database placeholder".utf8).write(
      to: root.appendingPathComponent(".kangaroo-todos.sqlite"))
    XCTAssertThrowsError(try LegacyImport.importDocument(from: source))
    try fm.removeItem(at: root.appendingPathComponent(".kangaroo-todos.sqlite"))
    try JSONValue.object(["document": .object(["sha256": .string("missing-rich-document")])])
      .encoded().write(to: source.appendingPathComponent("manifest.json"))
    XCTAssertThrowsError(try LegacyImport.importDocument(from: source))
    XCTAssertEqual(
      fm.fileExists(atPath: source.appendingPathComponent("document.json").path), false)
  }
  func testLegacyImportProcessCrashNeverPublishesPartialDocument() throws {
    let source = root.appendingPathComponent("source.md")
    let bytes = Data("# Crash check\n\ntext".utf8)
    try bytes.write(to: source)
    for point in ["copied", "publish"] {
      let target = root.appendingPathComponent(point + ".kangaroo")
      let process = Process()
      process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
      process.arguments = ["--crash-import", source.path, target.path, point]
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 73)
      XCTAssertEqual(FileManager.default.fileExists(atPath: target.path), false)
      XCTAssertEqual(try Data(contentsOf: source), bytes)
      XCTAssertNil(try LegacyImport.importDocument(from: source, to: target).warning)
    }
  }
}

extension BundleStoreTests {
  func testStandaloneMarkdownSourceEdits() throws {
    let url = root.appendingPathComponent("笔记.mdown")
    for (raw, edited) in [
      ("", "开始写作"),
      ("# 标题\n\n正文", "# 标题\n\n修改正文"),
      ("第一行\r\n\r\n* __斜体__\r\n* 末尾\r\n", "新第一行\r\n\r\n* __强调__\r\n* 末尾！\r\n"),
      ("首段\n\n![图](photo.png)\n\n正文\n", "首段\n\n![图](photo.png)\n\n改后\n"),
      ("* 上一项\n* 下一项\n\n保留 __粗体__\n", "* 上一项\n* 下一项\n\n保留 __格式__\n")
    ] {
      try Data(raw.utf8).write(to: url)
      let store = try BundleStore.openMarkdown(url)
      try store.save(MarkdownImport.parse(edited))
      XCTAssertEqual(try Data(contentsOf: url), Data(edited.utf8))
    }
    try Data("abc".utf8).write(to: url)
    let store = try BundleStore.openMarkdown(url)
    let literal = JSONValue.object(["type":.string("doc"), "content":.array([.paragraph("# 原样")])])
    try store.save(literal)
    XCTAssertEqual(try BundleStore.openMarkdown(url).originalDocument.children.first?.type, "paragraph")
    let lines = (0..<650).map { "段落 \($0) 文字" }.joined(separator: "\n\n")
    let long = "* __强调__\n\n" + lines + "\n\n* __结尾__\n"
    try Data(long.utf8).write(to: url)
    let large = try BundleStore.openMarkdown(url)
    let changed = long.replacingOccurrences(of: "段落 350 文字", with: "段落 350 文本")
    try large.save(MarkdownImport.parse(changed))
    XCTAssertEqual(try Data(contentsOf: url), Data(changed.utf8))
  }

  func testStandaloneMarkdownGuards() throws {
    try checkStandalonePackageBoundaries()
    let fm = FileManager.default
    let url = root.appendingPathComponent("source.mkd")
    try Data([0xff, 0xfe]).write(to: url)
    XCTAssertThrowsError(try BundleStore.openMarkdown(url))
    try Data("start".utf8).write(to: url)
    let link = root.appendingPathComponent("link.md")
    try fm.createSymbolicLink(at: link, withDestinationURL: url)
    XCTAssertThrowsError(try BundleStore.openMarkdown(link))
    let package = try make()
    XCTAssertThrowsError(try BundleStore.openMarkdown(package.url.appendingPathComponent("text.md")))
    let store = try BundleStore.openMarkdown(url)
    let modified = try MarkdownImport.parse("new")
    XCTAssertThrowsError(try store.save(modified, beforeWrite: { _ in try Data("other".utf8).write(to: url) }))
    XCTAssertEqual(try Data(contentsOf: url), Data("other".utf8))
    let target = root.appendingPathComponent("选定.md")
    try Data("selected".utf8).write(to: target)
    let token = try BundleDestination.inspect(target)
    try Data("changed".utf8).write(to: target)
    XCTAssertThrowsError(try store.saveMarkdownAs(modified, to: target, resources: AssetTree(), replacing: token))
    XCTAssertEqual(try Data(contentsOf: target), Data("changed".utf8))
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasSuffix(".tmp") }, false)
  }

  private func checkStandalonePackageBoundaries() throws {
    let fm = FileManager.default
    let bytes = Data("# 旧文稿".utf8)
    let edited = try MarkdownImport.parse("# 修改")
    func file(_ path: String, _ data: Data) throws -> URL {
      let url = root.appendingPathComponent(path)
      try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url)
      return url
    }
    let plain = try file("text Markdown/text.md", bytes)
    let note = try BundleStore.openMarkdown(plain)
    XCTAssertEqual(LegacyImport.isDocumentPackageDirectory(plain.deletingLastPathComponent()), false)
    _ = try file("项目/manifest.json", Data("{}".utf8))
    let readme = try file("项目/README.md", bytes)
    XCTAssertEqual(try BundleStore.openMarkdown(readme).isMarkdownFile, true)

    let text = try file("旧包/text.md", bytes)
    let old = try BundleStore.openMarkdown(text)
    let attachment = try file("旧包/attachments/其他.md", bytes)
    let document = try MarkdownImport.parse("# 旧文稿").encoded()
    // A background sync can supply the rich document after the file opened.
    do {
      try old.save(edited, beforeWrite: { _ in _ = try file("旧包/document.json", document) })
      throw BundleFailure("A standalone writer overwrote an incoming package.")
    } catch is BundleFileConflict {}
    let folder = text.deletingLastPathComponent()
    XCTAssertEqual(LegacyImport.isDocumentPackageDirectory(folder), true)
    XCTAssertThrowsError(try BundleStore.openMarkdown(text))
    XCTAssertThrowsError(try BundleStore.openMarkdown(attachment))
    XCTAssertThrowsError(try old.save(edited))
    let alias = root.appendingPathComponent("入口")
    try fm.createSymbolicLink(at: alias, withDestinationURL: attachment.deletingLastPathComponent())
    XCTAssertThrowsError(try BundleStore.openMarkdown(alias.appendingPathComponent("其他.md")))
    let target = alias.appendingPathComponent("新增.md")
    XCTAssertThrowsError(try note.saveMarkdownAs(edited, to: target, resources: AssetTree(), replacing: nil))
    XCTAssertEqual(fm.fileExists(atPath: target.path), false)
    // Opening the entire legacy package must still import a separate copy.
    XCTAssertNil(try LegacyImport.importDocument(from: folder).warning)
    XCTAssertEqual(try Data(contentsOf: text), bytes)
    XCTAssertEqual(try Data(contentsOf: attachment), bytes)
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("document.json")), document)

    for marker in ["manifest.json", "info.json"] {
      let projection = try file("\(marker)-package/text.markdown", bytes)
      _ = try file("\(marker)-package/\(marker)", Data("{}".utf8))
      XCTAssertThrowsError(try BundleStore.openMarkdown(projection))
    }
    let nested = try file("资料.TeXtBuNdLe/assets/说明.md", bytes)
    XCTAssertThrowsError(try BundleStore.openMarkdown(nested))
  }

  func testStandaloneMarkdownAssets() throws {
    let fm = FileManager.default
    let url = root.appendingPathComponent("attachments.md")
    try Data("before".utf8).write(to: url)
    let store = try BundleStore.openMarkdown(url)
    let directory = root.appendingPathComponent("attachments")
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    let first = "attachments/a.png", second = "attachments/b.png"
    let other = root.appendingPathComponent(second)
    try Data([3]).write(to: other)
    let data = [first: Data([1]), second: Data([2])]
    let document = try MarkdownImport.parse("![A](attachments/a.png)\n\n![B](attachments/b.png)")
    XCTAssertThrowsError(try store.save(document, assets: data))
    XCTAssertEqual(try Data(contentsOf: url), Data("before".utf8))
    XCTAssertEqual(try Data(contentsOf: other), Data([3]))
    XCTAssertEqual(fm.fileExists(atPath: root.appendingPathComponent(first).path), false)
    try fm.removeItem(at: other)
    try store.save(document, assets: data)
    let loaded = try BundleStore.openMarkdown(url)
    // Markdown has no persistent image IDs. Compare every persisted field.
    func persisted(_ node: JSONValue) -> JSONValue {
      guard node.type == "image" else { return node }
      var result = node
      result["attrs"]["id"] = .null
      return result
    }
    XCTAssertEqual(loaded.originalDocument.children.map(persisted), document.children.map(persisted))
    for (path, bytes) in data { XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(path)), bytes) }
    let folder = root.appendingPathComponent("new")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let target = folder.appendingPathComponent("copy.md")
    let changed = try MarkdownImport.parse("![A](attachments/a.png)\n\n![C](attachments/c.png)")
    let pending = AssetTree(files: ["attachments/c.png": Data([7])])
    let copy = try loaded.saveMarkdownAs(changed, to: target, resources: pending, replacing: nil)
    let links = copy.originalDocument.children.filter { $0.type == "image" }.map { $0["attrs"]["src"].string }
    XCTAssertEqual(links, ["../attachments/a.png", "attachments/c.png"])
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("attachments/c.png")), Data([7]))
    XCTAssertEqual(fm.fileExists(atPath: root.appendingPathComponent("attachments/c.png").path), false)
    XCTAssertEqual(try BundleStore.openMarkdown(url).originalDocument.children.map(persisted), document.children.map(persisted))
  }
}
