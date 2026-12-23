import Foundation
import KangarooCore

extension BundleStoreTests {
  func testAttachmentNamesPreserveBasenameAndReserveEveryNamespace() throws {
    let store = try make()
    let fm = FileManager.default
    let name = "报告 #100%.pdf"
    XCTAssertEqual(
      try AttachmentNames.unique(filename: name, root: store.url, staged: [:]),
      "attachments/" + name)
    try Data([1]).write(to: store.url.appendingPathComponent("attachments/" + name))
    try fm.createDirectory(
      at: store.url.appendingPathComponent("attachments/报告 #100%-01.pdf"),
      withIntermediateDirectories: true)
    let staged = [
      "attachments/报告 #100%-02.pdf": Data([2]), "attachments/报告 #100%-03.pdf/child": Data([3]),
    ]
    for (i, recovery) in [
      ".kangaroo-session-history", ".kangaroo-recovery", "recovery", ".kangaroo-recoery",
    ].enumerated() {
      let file = store.url.appendingPathComponent(recovery + "/attachments/报告 #100%-0\(i + 4).pdf")
      try fm.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data([4]).write(to: file)
    }
    try fm.createSymbolicLink(
      at: store.url.appendingPathComponent("attachments/报告 #100%-08.pdf"),
      withDestinationURL: root.appendingPathComponent("missing"))
    XCTAssertEqual(
      try AttachmentNames.unique(
        filename: name, root: store.url, staged: staged,
        directories: ["attachments/报告 #100%-09.pdf"]), "attachments/报告 #100%-10.pdf")
    XCTAssertEqual(
      try Data(contentsOf: store.url.appendingPathComponent("attachments/" + name)), Data([1]))
    let caseSensitive =
      try store.url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
      .volumeSupportsCaseSensitiveNames == true
    XCTAssertEqual(
      try AttachmentNames.unique(
        filename: "Test.txt", root: store.url, staged: ["attachments/test.txt": Data()]),
      caseSensitive ? "attachments/Test.txt" : "attachments/Test-01.txt")
  }
  func testAttachmentImageNamesMatchTimestampNonceAndHistoryReservations() throws {
    let store = try make()
    try Data([1]).write(to: store.url.appendingPathComponent("recovery"))
    let date = ISO8601DateFormatter().date(from: "2026-12-01T12:34:56Z")!
    let nonce = "12345678-90ab-cdef-1234-567890abcdef"
    let path = "attachments/images/image-20261201-123456Z-1234567890ab.png"
    XCTAssertEqual(
      try AttachmentNames.image(root: store.url, staged: [:], date: date, nonce: nonce), path)
    let reserved = store.url.appendingPathComponent(
      ".kangaroo-recovery/images/image-20261201-123456Z-1234567890ab-01.png")
    try FileManager.default.createDirectory(
      at: reserved.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([1]).write(to: reserved)
    XCTAssertEqual(
      try AttachmentNames.image(root: store.url, staged: [path: Data()], date: date, nonce: nonce),
      "attachments/images/image-20261201-123456Z-1234567890ab-02.png")
    XCTAssertThrowsError(
      try AttachmentNames.image(root: store.url, staged: [:], date: date, nonce: "../unsafe"))
    XCTAssertThrowsError(
      try AttachmentNames.image(
        root: store.url, staged: ["attachments/images": Data([1])], date: date, nonce: nonce))
    XCTAssertEqual(
      try AttachmentNames.unique(filename: "saved.jpg", root: store.url, staged: [:], image: true),
      "attachments/images/saved.jpg")
  }
  func testForeignAssetSameRelativePathGetsIndependentIdentity() throws {
    let store = try make()
    let path = "attachments/report.pdf"
    let doc = assetDocument(path)
    for tree in [false, true] {
      let result: [JSONValue]
      if tree {
        result = try DocumentAssets.transplantTree(
          doc.children, snapshot: AssetTree(files: [path: Data([1])]), into: store.url,
          staged: AssetTree(), sameBundle: false
        ).nodes
      } else {
        result = try DocumentAssets.transplant(
          doc.children, bytes: [path: Data([1])], into: store.url, staged: [:], sameBundle: false
        ).nodes
      }
      XCTAssertEqual(result[0]["attrs"]["href"], doc.children[0]["attrs"]["href"])
      XCTAssertEqual(result[0]["attrs"]["identity"], .null)
      XCTAssertEqual(result[0]["attrs"]["id"] == doc.children[0]["attrs"]["id"], false)
      XCTAssertEqual(result[0]["attrs"]["future"], .bool(true))
    }
    var image = doc.children[0]
    image["type"] = .string("image")
    image["attrs"]["src"] = .string("assets/photo.jpg")
    let copied = try DocumentAssets.transplantTree(
      [image], snapshot: AssetTree(files: ["assets/photo.jpg": Data([2])]), into: store.url,
      staged: AssetTree(), sameBundle: false)
    XCTAssertEqual(copied.nodes[0]["attrs"]["src"], .string("attachments/images/photo.jpg"))
    XCTAssertEqual(copied.staged.files["attachments/images/photo.jpg"], Data([2]))
  }
}
