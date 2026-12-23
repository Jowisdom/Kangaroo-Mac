import Foundation
import KangarooCore

extension BundleStoreTests {
  func testDetachedSavedBundleCanSaveAsWithEncodedURL() throws {
    let sourceURL = URL(
      fileURLWithPath: root.path + "/ASCII source 中文.kangaroo", isDirectory: false)
    let source = try BundleStore.create(at: sourceURL)
    let writer = source.detachedSaveCopy()
    let document = edited(source)
    try writer.save(document)
    let before = try files(writer.url)
    let target = root.appendingPathComponent("副本 with spaces.kangaroo")
    let copy = try writer.saveAs(document, to: target)
    XCTAssertEqual(copy.originalDocument.children.dropFirst().map { $0 }, document.children)
    XCTAssertEqual(try files(writer.url), before)
    XCTAssertEqual(try BundleStore(url: target).originalDocument, copy.originalDocument)
  }
  func testDetachedSaveKeepsEditorBaselineIndependent() throws {
    let original = try make()
    let copy = original.detachedSaveCopy()
    let baseline = original.originalDocument
    let manifest = original.manifest
    let changed = edited(original)
    try copy.save(changed)
    XCTAssertEqual(original.originalDocument, baseline)
    XCTAssertEqual(original.manifest, manifest)
    XCTAssertEqual(copy.originalDocument, changed)
    XCTAssertEqual(try BundleStore(url: original.url).originalDocument, changed)
    XCTAssertThrowsError(try original.save(edited(copy)))
  }

  func testDetachedSaveDoesNotAdoptExternalBaseline() throws {
    let original = try make()
    let outside = try BundleStore(url: original.url)
    try outside.save(.object(["type": .string("doc"), "content": .array([.paragraph("外部修改")])]))
    let bytes = try files(original.url)
    let copy = original.detachedSaveCopy()
    XCTAssertThrowsError(try copy.save(edited(original)))
    XCTAssertEqual(try files(original.url), bytes)
    XCTAssertEqual(copy.originalDocument, original.originalDocument)
  }

  func testSyncReplacingWrittenFileDoesNotReportSuccess() throws {
    let fm = FileManager.default
    for (stage, name) in ["document.json", "text.md", "manifest.json"].enumerated() {
      let store = try BundleStore.create(at: root.appendingPathComponent("sync-\(stage).kangaroo"))
      let writer = store.detachedSaveCopy()
      let external = Data("外部版本".utf8)
      let file = store.url.appendingPathComponent(name)
      let manifest = store.url.appendingPathComponent("manifest.json")
      let before = try Data(contentsOf: manifest)
      XCTAssertThrowsError(try writer.save(edited(store), afterWrite: { step in
        if step == stage { try external.write(to: file, options: .atomic) }
      }))
      XCTAssertEqual(try Data(contentsOf: file), external)
      if stage < 2 { XCTAssertEqual(try Data(contentsOf: manifest), before) }
      XCTAssertEqual(writer.originalDocument, store.originalDocument)
      XCTAssertEqual(writer.manifest, store.manifest)
      let records = try fm.contentsOfDirectory(atPath: store.url.appendingPathComponent(".native-recovery").path)
      XCTAssertEqual(records.count, 1)
      XCTAssertThrowsError(try BundleStore(url: store.url))
      XCTAssertEqual(try Data(contentsOf: file), external)
    }
  }
}
