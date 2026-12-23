import Foundation
import KangarooCore

extension BundleStoreTests {
  func testRecoveryCopyUsesOnlyLocalDataWhenSourceIsLost() throws {
    let fm = FileManager.default
    let retained = "attachments/草稿文件/保存.bin", missing = "attachments/旧附件.bin"
    let tree = AssetTree(files: [retained: Data([0, 1, 2]), "attachments/undo": Data([1])],
      directories: ["attachments/草稿文件", "attachments/草稿文件/空目录"])
    func attachment(_ path: String) -> JSONValue {
      .object(["type": .string("kangarooAttachment"),
        "attrs": .object(["href": .string(DocumentAssets.encodedPath(path)), "label": .string("文件")])])
    }
    let document: JSONValue = .object(["type": .string("doc"), "localMetadata": .bool(true),
      "content": .array([.paragraph("最新编辑"), attachment("attachments/草稿文件"), attachment(missing)])])
    for kind in ["moved", "corrupt", "replaced"] {
      let original = root.appendingPathComponent(kind + ".kangaroo")
      let store = try BundleStore.create(at: original)
      if kind == "corrupt" {
        try Data([0xff]).write(to: original.appendingPathComponent("manifest.json"))
      } else {
        try fm.moveItem(at: original, to: root.appendingPathComponent(kind + "-old.kangaroo"))
        if kind == "replaced" {
          _ = try BundleStore.create(at: original)
          try Data([0xff]).write(to: original.appendingPathComponent(missing))
        }
      }
      let before = try BundleDestination.inspect(original)
      let target = root.appendingPathComponent(kind + "-recovered.kangaroo")
      do {
        try store.save(document)
        XCTAssertEqual(false, true)
      } catch is BundleFileConflict {}
      do {
        _ = try store.saveAs(document, to: target, resolvingConflict: true)
        XCTAssertEqual(false, true)
      } catch let failure as BundleCopyUnavailable { XCTAssertEqual(failure.missingReferences.isEmpty, true) }
      let saved = try store.saveLocalRecoveryCopy(document, to: target, resources: tree)
      XCTAssertEqual(saved.originalDocument, document)
      let reopened = try BundleStore(url: target)
      XCTAssertNil(reopened.warning)
      XCTAssertEqual(reopened.originalDocument, document)
      XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent(retained)), tree.files[retained])
      XCTAssertEqual(fm.fileExists(atPath: target.appendingPathComponent("attachments/草稿文件/空目录").path), true)
      XCTAssertEqual(fm.fileExists(atPath: target.appendingPathComponent("attachments/undo").path), false)
      XCTAssertEqual(fm.fileExists(atPath: target.appendingPathComponent(missing).path), false)
      XCTAssertEqual(try BundleDestination.inspect(original), before)
      XCTAssertThrowsError(try store.saveLocalRecoveryCopy(document, to: original, resources: tree))
      XCTAssertThrowsError(try store.saveLocalRecoveryCopy(document, to: target, resources: tree))
    }
    let origin = try make()
    // A recovered tab owns an empty scratch package. With no inline references
    // there is no missing-file warning to save the original sidebar inventory.
    let originalNote = try BundleStore.create(at: root.appendingPathComponent("周报.kangaroo"))
    try originalNote.save(.object(["type": .string("doc"), "content": .array([.paragraph("旧正文")])]))
    let sidebarFile = originalNote.url.appendingPathComponent("attachments/仅在侧栏.bin")
    let sidebarData = Data([0, 1, 2, 255])
    try sidebarData.write(to: sidebarFile)
    let replacement = try BundleDestination.inspect(originalNote.url)
    let draft = edited(origin)
    XCTAssertThrowsError(try origin.saveAs(draft, to: originalNote.url, replacing: replacement, restoringSnapshot: true))
    XCTAssertEqual(try BundleDestination.inspect(originalNote.url), replacement)
    XCTAssertEqual(try Data(contentsOf: sidebarFile), sidebarData)
    let markdown = root.appendingPathComponent("周报.md")
    let markdownBytes = Data("# 手稿\r\n".utf8)
    try markdownBytes.write(to: markdown)
    XCTAssertThrowsError(try origin.saveAs(draft, to: markdown,
      replacing: BundleDestination.inspect(markdown), restoringSnapshot: true))
    XCTAssertEqual(try Data(contentsOf: markdown), markdownBytes)
    let recovered = root.appendingPathComponent("周报 恢复副本.kangaroo")
    _ = try origin.saveAs(draft, to: recovered, restoringSnapshot: true)
    XCTAssertEqual(try BundleStore(url: recovered).originalDocument, draft)
    XCTAssertEqual(try BundleDestination.inspect(originalNote.url), replacement)
    let collision = root.appendingPathComponent("race-recovery.kangaroo")
    XCTAssertThrowsError(try origin.saveLocalRecoveryCopy(document, to: collision, resources: tree, checkpoint: {
      _ = try BundleStore.create(at: collision)
    }))
    XCTAssertEqual(try BundleStore(url: collision).originalDocument, .emptyDocument)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".kangaroo-rescue-") }, false)
    let incomplete = root.appendingPathComponent("available.kangaroo")
    XCTAssertThrowsError(try origin.saveAs(document, to: incomplete, allowedMissingReferences: [missing]))
    let partial = try origin.saveAs(document, to: incomplete, assets: tree.files, directories: tree.directories,
      restoringSnapshot: true, allowedMissingReferences: [missing])
    XCTAssertEqual(partial.originalDocument, document)
    XCTAssertEqual(try Data(contentsOf: incomplete.appendingPathComponent(retained)), tree.files[retained])
    XCTAssertThrowsError(try origin.saveAs(document, to: incomplete,
      replacing: BundleDestination.inspect(incomplete), allowedMissingReferences: [missing]))

    let sourceFile = origin.url.appendingPathComponent(missing)
    try Data([1]).write(to: sourceFile)
    let newBytes = [missing: Data([2])]
    do {
      try origin.save(document, assets: newBytes)
      throw BundleFailure("Expected staged attachment conflict")
    } catch is BundleFileConflict {}
    do {
      _ = try origin.saveAs(document, to: root.appendingPathComponent("asset-conflict.kangaroo"),
        assets: newBytes, resolvingConflict: true)
      throw BundleFailure("Expected a recovery option for an occupied attachment path")
    } catch is BundleCopyUnavailable {}
    XCTAssertEqual(try Data(contentsOf: sourceFile), Data([1]))

    let published = root.appendingPathComponent("sync-after-rename.kangaroo")
    let external = Data("外部覆盖".utf8)
    XCTAssertThrowsError(try origin.saveAs(edited(origin), to: published, afterPublish: {
      try? external.write(to: published.appendingPathComponent("text.md"), options: .atomic)
    }))
    XCTAssertEqual(try Data(contentsOf: published.appendingPathComponent("text.md")), external)
  }

  func testConflictCopyPreservesHeadingAndSourceIdentity() throws {
    let store = try make()
    let local: JSONValue = .object(["type": .string("doc"), "content": .array([
      .object(["type": .string("heading"), "attrs": .object(["level": .number(2)]),
        "content": .array([.text("标题里有"),
          .object(["type": .string("text"), "text": .string("本地修改"),
            "marks": .array([.object(["type": .string("bold")])])])])]),
      .paragraph("只在标签里")
    ])])
    let original = store.originalDocument
    let external = try BundleStore(url: store.url)
    let target = root.appendingPathComponent("保留本地副本.kangaroo")
    try Data("外部更新".utf8).write(to: store.url.appendingPathComponent("text.md"))
    let before = try BundleDestination.inspect(store.url)
    XCTAssertThrowsError(try store.save(local))
    XCTAssertThrowsError(try store.saveAs(local, to: target))
    let copy = try store.saveAs(local, to: target, resolvingConflict: true)
    XCTAssertNil(copy.warning)
    XCTAssertEqual(copy.originalDocument, local)
    XCTAssertEqual(copy.manifest["documentId"] != store.manifest["documentId"], true)
    XCTAssertEqual(try BundleDestination.inspect(store.url), before)
    XCTAssertEqual(store.originalDocument, original)
    XCTAssertThrowsError(try store.save(local))

    // A real first commit declares the format and changes all three files.
    try Data("\n".utf8).write(to: store.url.appendingPathComponent("text.md"))
    try external.save(edited(store))
    let next = root.appendingPathComponent("首次保存冲突.kangaroo")
    let branch = try store.saveAs(local, to: next, resolvingConflict: true)
    XCTAssertEqual(branch.originalDocument, local)
    XCTAssertEqual(try BundleStore(url: store.url).originalDocument, external.originalDocument)
    let refused = root.appendingPathComponent("拒绝.kangaroo")
    try external.updateWorkspaceMetadata(reseedIdentity: true)
    XCTAssertThrowsError(try store.saveAs(local, to: refused, resolvingConflict: true))
    XCTAssertEqual(FileManager.default.fileExists(atPath: refused.path), false)
  }

  func testSaveAsPreservesRichDocumentAndResources() throws {
    let source = try make()
    var doc = edited(source)
    doc["futureRoot"] = .object(["keep": .bool(true)])
    let task: JSONValue = .object([
      "type": .string("taskList"),
      "content": .array([
        .object([
          "type": .string("taskItem"),
          "attrs": .object([
            "id": .string("stable-task"),
            "calendar": .object(["startDate": .string("2026-11-30")]), "checked": .bool(true),
          ]),
          "content": .array([.paragraph("安排")]),
        ])
      ]),
    ])
    doc["content"] = .array(doc.children + [task])
    try source.save(doc)
    let resource = source.url.appendingPathComponent("assets/资料/空目录")
    try FileManager.default.createDirectory(at: resource, withIntermediateDirectories: true)
    let resourceFile = resource.deletingLastPathComponent().appendingPathComponent("unknown.bin")
    let bytes = Data([0, 255, 10, 13, 1])
    try bytes.write(to: resourceFile)
    let baseline = try files(source.url)
    var unsaved = doc
    unsaved["content"] = .array(
      doc.children + [
        .object([
          "type": .string("image"),
          "attrs": .object(["src": .string("attachments/new.png"), "future": .string("keep")]),
        ])
      ])
    let target = root.appendingPathComponent("副本.kangaroo")
    let saved = try source.saveAs(
      unsaved, to: target, assets: ["attachments/new.png": bytes, "attachments/orphan.bin": bytes])
    XCTAssertEqual(saved.originalDocument.children.dropFirst().map { $0 }, unsaved.children)
    XCTAssertEqual(saved.originalDocument["futureRoot"], doc["futureRoot"])
    XCTAssertEqual(saved.originalDocument.children[0].children[0]["text"].string, "副本")
    XCTAssertEqual(try files(source.url), baseline)
    XCTAssertEqual(
      try Data(contentsOf: target.appendingPathComponent("assets/资料/unknown.bin")), bytes)
    XCTAssertEqual(
      FileManager.default.fileExists(atPath: target.appendingPathComponent("assets/资料/空目录").path),
      true)
    XCTAssertEqual(
      try Data(contentsOf: target.appendingPathComponent("attachments/new.png")), bytes)
    XCTAssertEqual(
      FileManager.default.fileExists(
        atPath: target.appendingPathComponent("attachments/orphan.bin").path), false)
    XCTAssertEqual(saved.manifest["documentId"] != source.manifest["documentId"], true)
    XCTAssertEqual(saved.manifest["revision"].int, 1)
    XCTAssertNil(saved.warning)
    var edit = saved.originalDocument
    edit["content"] = .array(edit.children + [.paragraph("继续写")])
    try saved.save(edit)
    XCTAssertEqual(try BundleStore(url: target).originalDocument, edit)
  }

  func testSaveAsAtomicReplacementAndDestinationChanges() throws {
    let source = try make()
    let target = try BundleStore.create(at: root.appendingPathComponent("目标.kangaroo"))
    try target.save(edited(target))
    let original = try files(target.url)
    XCTAssertThrowsError(try source.saveAs(edited(source), to: target.url))
    XCTAssertEqual(try files(target.url), original)
    let token = try BundleDestination.inspect(target.url)
    XCTAssertThrowsError(
      try source.saveAs(
        edited(source), to: target.url, replacing: token,
        checkpoint: { phase in
          if phase == "publish" { throw BundleFailure("injected publish failure") }
        }))
    XCTAssertEqual(try files(target.url), original)
    let saved = try source.saveAs(edited(source), to: target.url, replacing: token)
    XCTAssertNil(saved.warning)
    XCTAssertEqual(saved.originalDocument.children.last, edited(source).children.last)
    XCTAssertThrowsError(try source.saveAs(edited(source), to: target.url, replacing: token))
    XCTAssertEqual(try BundleStore(url: target.url).manifest, saved.manifest)
    let absent = root.appendingPathComponent("race.kangaroo")
    XCTAssertThrowsError(
      try source.saveAs(
        edited(source), to: absent,
        checkpoint: { phase in
          if phase == "publish" { try FileManager.default.copyItem(at: source.url, to: absent) }
        }))
    XCTAssertEqual(try BundleStore(url: absent).originalDocument, .emptyDocument)
    // A sync service does not have to honor NSFileCoordinator. Inject an
    // edit after the final check, immediately before the atomic exchange.
    let racing = try BundleStore.create(at: root.appendingPathComponent("late.kangaroo"))
    let expected = try BundleDestination.inspect(racing.url)
    let remote = Data("new on another Mac".utf8)
    let sidebar = "attachments/sidebar.bin"
    do {
      _ = try source.saveAs(edited(source), to: racing.url, replacing: expected, checkpoint: { phase in
        if phase == "commit" { try remote.write(to: racing.url.appendingPathComponent(sidebar)) }
      })
      throw BundleFailure("A racing destination was silently replaced")
    } catch let failure as BundleFileConflict {
      guard let backup = failure.preservedAt else { throw BundleFailure("Missing displaced version") }
      XCTAssertEqual(backup.deletingLastPathComponent().resolvingSymlinksInPath().path, root.resolvingSymlinksInPath().path)
      XCTAssertEqual(backup.lastPathComponent.hasPrefix("."), false)
      XCTAssertEqual(backup.pathExtension, "kangaroo")
      XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent(sidebar)), remote)
      XCTAssertEqual(try BundleStore(url: backup).originalDocument, racing.originalDocument)
      XCTAssertEqual(try BundleStore(url: racing.url).originalDocument.children.last, edited(source).children.last)
    }
    // An attachment committed only in the draft's sidebar is not a staged
    // editor asset. Reject first-save success if it vanishes after publication.
    try remote.write(to: source.url.appendingPathComponent(sidebar))
    let incomplete = root.appendingPathComponent("incomplete-first-save.kangaroo")
    XCTAssertThrowsError(try source.saveAs(edited(source), to: incomplete, preservingExistingHeading: true,
      afterPublish: { try? FileManager.default.removeItem(at: incomplete.appendingPathComponent(sidebar)) }))
    XCTAssertEqual(try Data(contentsOf: source.url.appendingPathComponent(sidebar)), remote)
    // Keep the approved previous destination too if the new generation
    // itself gets modified by a second writer just after exchange.
    let replaced = try BundleStore.create(at: root.appendingPathComponent("late-after.kangaroo"))
    let old = try BundleDestination.inspect(replaced.url)
    do {
      _ = try source.saveAs(edited(source), to: replaced.url, replacing: old, afterPublish: {
        try? Data([0]).write(to: replaced.url.appendingPathComponent(sidebar))
      })
      throw BundleFailure("Adopted a different published attachment")
    } catch let failure as BundleFileConflict {
      guard let original = failure.preservedAt else { throw BundleFailure("Missing pre-exchange version") }
      XCTAssertEqual(try BundleStore(url: original).originalDocument, replaced.originalDocument)
      XCTAssertEqual(try Data(contentsOf: replaced.url.appendingPathComponent(sidebar)), Data([0]))
    }
    let markdown = root.appendingPathComponent("Plan.MD")
    let baseline = Data("Plan A\r\n".utf8)
    let fromSync = Data("Plan C\r\n".utf8)
    try baseline.write(to: markdown)
    let opened = try BundleStore.openMarkdown(markdown)
    let local: JSONValue = .object(["type": .string("doc"), "content": .array([.paragraph("Plan B")])])
    do {
      try opened.save(local, beforeWrite: { phase in
        if phase == 1 { try fromSync.write(to: markdown, options: .atomic) }
      })
      throw BundleFailure("Markdown lost the last sync before publication")
    } catch let failure as BundleFileConflict {
      guard let backup = failure.preservedAt else { throw BundleFailure("Missing displaced Markdown") }
      XCTAssertEqual(backup.deletingLastPathComponent().resolvingSymlinksInPath().path, root.resolvingSymlinksInPath().path)
      XCTAssertEqual(backup.lastPathComponent.hasPrefix("."), false)
      XCTAssertEqual(backup.pathExtension, "MD")
      XCTAssertEqual(try Data(contentsOf: backup), fromSync)
      XCTAssertEqual(try Data(contentsOf: markdown), Data("Plan B\r\n".utf8))
      XCTAssertEqual(opened.savedMarkdownBytes, baseline)
    }
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: root.path).contains {
        $0.hasPrefix(".kangaroo-save-as-")
      }, false)
  }

  func testSaveAsRejectsUnsafeAndIncompleteSources() throws {
    let source = try make()
    let before = try files(source.url)
    XCTAssertThrowsError(try source.saveAs(edited(source), to: source.url))
    XCTAssertThrowsError(
      try source.saveAs(edited(source), to: source.url.appendingPathComponent("nested.kangaroo")))
    let target = root.appendingPathComponent("safe.kangaroo")
    var missing = edited(source)
    missing["content"] = .array(
      missing.children + [
        .object([
          "type": .string("image"), "attrs": .object(["src": .string("attachments/missing.png")]),
        ])
      ])
    XCTAssertThrowsError(try source.saveAs(missing, to: target))
    XCTAssertEqual(FileManager.default.fileExists(atPath: target.path), false)
    try FileManager.default.createSymbolicLink(
      at: source.url.appendingPathComponent("attachments/link"), withDestinationURL: root)
    XCTAssertThrowsError(try source.saveAs(edited(source), to: target))
    XCTAssertEqual(try files(source.url), before)
    XCTAssertEqual(FileManager.default.fileExists(atPath: target.path), false)
  }

  func testSaveAsDetectsSourceChangesAndCopyFailure() throws {
    let source = try make()
    let before = try files(source.url)
    let target = root.appendingPathComponent("失败.kangaroo")
    XCTAssertThrowsError(
      try source.saveAs(
        edited(source), to: target,
        checkpoint: { phase in
          if phase.hasPrefix("copy:") { throw BundleFailure("injected copy failure") }
        }))
    XCTAssertEqual(try files(source.url), before)
    XCTAssertEqual(FileManager.default.fileExists(atPath: target.path), false)
    let resource = source.url.appendingPathComponent("attachments/live.bin")
    try Data([1]).write(to: resource)
    XCTAssertThrowsError(
      try source.saveAs(
        edited(source), to: target,
        checkpoint: { phase in
          if phase == "publish" { try Data([2]).write(to: resource) }
        }))
    XCTAssertEqual(try Data(contentsOf: resource), Data([2]))
    XCTAssertEqual(FileManager.default.fileExists(atPath: target.path), false)
    try Data("external edit".utf8).write(to: source.url.appendingPathComponent("text.md"))
    XCTAssertThrowsError(try source.saveAs(edited(source), to: target))
    XCTAssertEqual(FileManager.default.fileExists(atPath: target.path), false)
  }

  func testSaveAsTitleKeepsRichMetadataAndCustomPaths() throws {
    let source = try make()
    var heading: JSONValue = .object([
      "type": .string("heading"), "attrs": .object(["level": .number(3), "future": .bool(true)]),
      "content": .array([
        .object([
          "type": .string("text"), "text": .string("旧标题"), "future": .number(7),
          "marks": .array([.object(["type": .string("bold")])]),
        ])
      ]),
    ])
    let document: JSONValue = .object([
      "type": .string("doc"), "content": .array([heading, .paragraph("正文")]),
    ])
    XCTAssertEqual(BundleStore.document(document, titled: "旧标题"), document)
    let draftTarget = root.appendingPathComponent("另选的文件名.kangaroo")
    _ = try source.saveAs(document, to: draftTarget, preservingExistingHeading: true)
    XCTAssertEqual(try BundleStore(url: draftTarget).originalDocument, document)
    var emptyHeading = heading
    emptyHeading["content"] = .array([])
    var emptyTitle = document
    emptyTitle["content"] = .array([emptyHeading, .paragraph("正文")])
    let blankTarget = root.appendingPathComponent("填充空标题.kangaroo")
    _ = try source.saveAs(emptyTitle, to: blankTarget, preservingExistingHeading: true)
    XCTAssertEqual(try BundleStore(url: blankTarget).originalDocument,
      BundleStore.document(emptyTitle, titled: "填充空标题"))
    try source.save(document)
    var manifest = source.manifest
    manifest["futureManifest"] = .object(["keep": .bool(true)])
    manifest["document"]["file"] = .string("nested/doc.json")
    manifest["markdown"]["file"] = .string("nested/projection.md")
    let nested = source.url.appendingPathComponent("nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try FileManager.default.moveItem(
      at: source.url.appendingPathComponent("document.json"),
      to: nested.appendingPathComponent("doc.json"))
    try FileManager.default.moveItem(
      at: source.url.appendingPathComponent("text.md"),
      to: nested.appendingPathComponent("projection.md"))
    try manifest.encoded().write(to: source.url.appendingPathComponent("manifest.json"))
    let reopened = try BundleStore(url: source.url)
    let target = try reopened.saveAs(document, to: root.appendingPathComponent("新标题.kangaroo"))
    var text = heading.children[0]
    text["text"] = .string("新标题")
    heading["content"] = .array([text])
    XCTAssertEqual(target.originalDocument.children[0], heading)
    XCTAssertEqual(target.originalDocument.children[1], document.children[1])
    XCTAssertEqual(target.manifest["futureManifest"], manifest["futureManifest"])
    XCTAssertEqual(target.manifest["document"]["file"].string, "nested/doc.json")
    XCTAssertNil(target.warning)
  }
  func testSaveAsProcessCrashNeverExposesPartialCopy() throws {
    let source = try make()
    let baseline = try files(source.url)
    for replace in [false, true] {
      for phase in ["copy:document.json", "publish", "published"] {
        let target = root.appendingPathComponent(
          "crash-\(replace)-\(phase.replacingOccurrences(of: ":", with: "-")).kangaroo")
        let old = replace ? try BundleStore.create(at: target) : nil
        let before = try old.map { try files($0.url) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--crash-save-as", source.url.path, target.path, phase]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 73)
        XCTAssertEqual(try files(source.url), baseline)
        if phase == "published" {
          let reopened = try BundleStore(url: target)
          XCTAssertNil(reopened.warning)
          XCTAssertEqual(reopened.originalDocument.children.last, .paragraph("crash snapshot 中文"))
        } else if let before {
          XCTAssertEqual(try files(target), before)
          XCTAssertNil(try BundleStore(url: target).warning)
        } else {
          XCTAssertEqual(FileManager.default.fileExists(atPath: target.path), false)
        }
      }
    }
  }

}
