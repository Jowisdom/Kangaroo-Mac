import AppKit
import KangarooCore

extension NativeApp {
  func htmlClipboardChecks() throws {
    let original = sessions
    let originalIndex = activeIndex
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "html-clipboard-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let pasteboard = NSPasteboard.withUniqueName()
    defer {
      pasteboard.releaseGlobally()
      sessions = original
      activeIndex = originalIndex
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("HTML clipboard: " + label) }
    }
    let source = Session(try BundleStore.create(at: root.appendingPathComponent("source.kangaroo")))
    let target = Session(try BundleStore.create(at: root.appendingPathComponent("target.kangaroo")))
    sessions = [source, target]
    activeIndex = 0
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    pasteboard.setString(
      "<h2>HTML 标题</h2><p>before <strong>bold</strong> <mark data-kangaroo-highlight='#ffcc00'>高亮</mark></p><ul><li>One<ul><li>Nested</li></ul></li></ul><table><tr><th colspan='2'>Header</th></tr><tr><td>A</td><td style='text-align:right;background-color:#eeffff'><em>B</em></td></tr></table>",
      forType: .html)
    try check(pasteDocument(from: pasteboard), "HTML-only clipboard paste")
    let imported = source.document
    try check(
      imported.children.map(\.type) == ["heading", "paragraph", "bulletList", "table"],
      "structural nodes retained")
    try check(
      imported.node(at: [1, 1])["marks"].array.contains(where: { $0.type == "bold" }),
      "bold survives HTML")
    try check(
      try TableGrid(imported.children[3]).cell(row: 0, column: 1)?.columnSpan == 2,
      "merged header retained")
    let aligned = textViews.first { $0.nodePath == [3, 1, 1, 0] }!
    try check(aligned.alignment == .right, "HTML cell alignment displayed")
    try check(
      imported.node(at: [3, 1, 1])["attrs"]["backgroundColor"].string == "#eeffff",
      "cell background retained")
    try check(
      !imported.node(at: [3, 1, 1, 0, 0])["marks"].array.contains(where: {
        $0.type == "textHighlight"
      }), "cell background does not become a text highlight")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-html.png")
    source.undo.undo()
    try check(source.document == .emptyDocument, "HTML paste one undo")
    source.undo.redo()
    try check(source.document == imported, "HTML paste redo exact")
    selectEntireDocument()
    try check(copyDocumentSelection(to: pasteboard), "copy exports HTML")
    let exported = pasteboard.string(forType: .html)!
    try check(
      exported.contains("<table>") && exported.contains("<strong>bold</strong>"),
      "export structural HTML")
    activeIndex = 1
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    pasteboard.clearContents()
    pasteboard.setString(exported, forType: .html)
    try check(pasteDocument(from: pasteboard), "HTML-only roundtrip")
    try check(target.document == imported, "HTML roundtrip structural fidelity")
    // Spreadsheet HTML goes into the current table, rather than becoming a nested table.
    restoreSelection(EditorSelection(path: [3, 1, 0, 0], range: NSRange(location: 0, length: 0)))
    pasteboard.clearContents()
    pasteboard.setString(
      "<table><tr><td><b>X</b></td><td>Y</td></tr><tr><td>Z</td><td>W</td></tr></table>",
      forType: .html)
    try check(pasteDocument(from: pasteboard), "HTML table paste at cell caret")
    try check(
      try TableGrid(target.document.children[3]).rows == 3, "HTML grid grows existing table")
    try check(
      target.document.node(at: [3, 1, 0, 0, 0])["marks"].array.first?.type == "bold",
      "HTML cell keeps bold")
    target.undo.undo()
    try check(target.document == imported, "table HTML paste one undo")
    // A data-URI image has no filesystem dependency on the producing application.
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32)!
    for i in 0..<16 { bitmap.bitmapData![i] = 255 }
    let png = bitmap.representation(using: .png, properties: [:])!
    target.document = .emptyDocument
    target.undo.removeAllActions()
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    pasteboard.clearContents()
    pasteboard.setString(
      "<p>Before<b><span><img src='data:image/png;base64,\(png.base64EncodedString())' alt='中文图片' width='200'></span></b>After</p>",
      forType: .html)
    try check(pasteDocument(from: pasteboard), "embedded image HTML paste")
    try check(
      target.document.children.map(\.type) == ["paragraph", "image", "paragraph"],
      "inline HTML image becomes block without losing neighboring text")
    try check(
      target.stagedAssets.count == 1 && target.stagedAssets.values.first == png,
      "image bytes staged")
    try check(
      target.stagedAssets.keys.first?.hasPrefix("attachments/images/image-") == true,
      "HTML embedded images share native image filename rules")
    let withImage = target.document
    target.undo.undo()
    try check(
      target.document == .emptyDocument && target.stagedAssets.isEmpty,
      "image and text undo together")
    target.undo.redo()
    try check(target.document == withImage && target.stagedAssets.count == 1, "image redo")
    selectEntireDocument()
    try check(copyDocumentSelection(to: pasteboard), "image HTML export")
    try check(
      pasteboard.string(forType: .html)?.contains("data:image/png;base64,") == true,
      "image export self-contained")
    try target.store.save(target.document, assets: target.stagedAssets)
    try check(
      try BundleStore(url: target.store.url).originalDocument == withImage,
      "HTML document save/reopen")
    try check(pasteboard.string(forType: .init("text/markdown"))?.contains("Before") == true, "Markdown export")
    let wire = pasteboard.data(forType: Self.v3SliceType)!
    pasteboard.clearContents()
    pasteboard.setData(wire, forType: Self.v3SliceType)
    pasteboard.setString("fallback", forType: .string)
    activeIndex = 0
    render()
    selectEntireDocument()
    try check(pasteDocument(from: pasteboard), "v3-only paste")
    try check(source.document.children.map(\.type) == withImage.children.map(\.type)
      && source.stagedAssets.values.contains(png), "v3 document assets transferred")
    source.undo.undo()
    try check(source.document == imported && source.stagedAssets.isEmpty, "undo cross-bundle transfer")
    pasteboard.clearContents()
    let cut = RichClipboard(version: 1, sourceBundle: target.store.url.path,
      slice: DocumentSlice(content: [.text("原版剪切")]), isCut: true, assets: nil)
    pasteboard.setData(try cut.v3Data(), forType: Self.v3SliceType)
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    try check(pasteDocument(from: pasteboard) && textViews.first?.string.hasPrefix("原版剪切") == true,
      "cut without attachments")
    source.undo.undo()
    pasteboard.clearContents()
    pasteboard.setString("<b>忽略</b>", forType: .html)
    pasteboard.setString("文字 $a+b$\r\n\\[\r\nx+y\r\n\\]\n尾", forType: .string)
    restoreSelection(EditorSelection(path: [1], range: NSRange(location: 9, length: 0)))
    try check(pasteDocument(from: pasteboard), "plain before HTML")
    try check(source.document.children[1].children.contains { $0.type == "kangarooInlineMath" }
      && source.document.children[1].children.contains { $0["text"].string.contains("文字") && $0["marks"].array.first?.type == "bold" }
      && source.document.children[2].type == "kangarooBlockMath", "active marks and math")
    source.undo.undo()
    pasteboard.clearContents()
    pasteboard.setString("# literal $m$", forType: .init("net.daringfireball.markdown"))
    selectEntireDocument()
    try check(pasteDocument(from: pasteboard) && source.document.children[0].type == "paragraph"
      && source.document.children[0].children.last?.type == "kangarooInlineMath", "Markdown-only paste")
    source.undo.undo()
    let local = root.appendingPathComponent("中文 测试.txt")
    try Data([3]).write(to: local)
    for value in [local.path, local.absoluteString] {
      pasteboard.clearContents()
      pasteboard.setString(value, forType: .string)
      restoreSelection(EditorSelection(path: [1], range: NSRange(location: 0, length: 0)))
      try check(pasteDocument(from: pasteboard)
        && source.document.node(at: [1, 0])["marks"].array.first?["attrs"]["href"].string == local.absoluteString
        && source.stagedAssets.isEmpty, "absolute path becomes an editable file link")
      source.undo.undo()
    }
    let folder = FileWrapper(directoryWithFileWrappers: [
      "a.txt": FileWrapper(regularFileWithContents: Data([1, 2, 3])),
      "空目录": FileWrapper(directoryWithFileWrappers: [:])])
    folder.preferredFilename = "资料"
    let rtfd = NSAttributedString(attachment: NSTextAttachment(fileWrapper: folder))
    pasteboard.clearContents()
    pasteboard.setData(rtfd.rtfd(from: NSRange(location: 0, length: rtfd.length), documentAttributes: [:])!, forType: .rtfd)
    selectEntireDocument()
    try check(pasteDocument(from: pasteboard) && source.stagedDirectories.contains { $0.hasSuffix("/空目录") }
      && source.stagedAssets.values.contains(Data([1, 2, 3])), "RTFD nested directory")
    source.undo.undo()
    try check(source.document == imported && source.stagedDirectories.isEmpty && source.stagedAssets.isEmpty, "RTFD undo")
    let fragment = "<strong>你好</strong>"
    let format = "Version:1.0\r\nStartHTML:-1\r\nEndHTML:-1\r\nStartFragment:%010d\r\nEndFragment:%010d\r\n"
    let offset = String(format: format, 0, 0).utf8.count + "前缀".utf8.count
    let cf = String(format: format, offset, offset + fragment.utf8.count) + "前缀" + fragment + "后缀"
    pasteboard.clearContents()
    pasteboard.setData(Data(cf.utf8), forType: .html)
    try check(pasteboard.decodedClipboardHTML == fragment, "CF_HTML byte offsets")
    pasteboard.clearContents()
    pasteboard.setData(fragment.data(using: .utf16)!, forType: .html)
    try check(pasteboard.decodedClipboardHTML == fragment, "UTF16 HTML")
    print("PASS native v3 slices, mixed plain and Markdown formulas, CF_HTML and nested RTFD directories")
    // HTML alone cannot make the application read arbitrary local files.
    let unrelated = root.appendingPathComponent("unrelated.bin")
    try Data([1, 2, 3]).write(to: unrelated)
    pasteboard.clearContents()
    pasteboard.setString("<img src='\(unrelated.absoluteString)'>", forType: .html)
    var refused = false
    do { _ = try htmlPaste(pasteboard, session: target) } catch { refused = true }
    try check(
      refused && target.document == withImage, "external file reference not read by HTML alone")
    print(
      "PASS native HTML clipboard: headings, lists, merged tables, marks, HTML-only copy/paste, spreadsheet cells, embedded images, composite undo and save/reopen"
    )
  }
}
