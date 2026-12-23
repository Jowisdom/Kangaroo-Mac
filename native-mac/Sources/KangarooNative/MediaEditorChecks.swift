import AVKit
import AppKit
import KangarooCore
import PDFKit

private final class MediaResponseFixture: URLProtocol {
  static var image: Data?
  static var retrySucceeds = false
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    if let url = request.url, url.host == "example.invalid",
      url.path == "/picture" || (url.path == "/retry" && Self.retrySucceeds), let data = Self.image {
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "image/png", "Content-Length": String(data.count)])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    let length = request.url?.path == "/too-large" ? RemoteMedia.limit + 1 : 4
    let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Length": String(length)])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data([1,2]))
    client?.urlProtocol(self, didLoad: Data([3,4]))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

extension NativeApp {
  func configureImageCheck(_ configuration: URLSessionConfiguration, url: URL) {
    // The real network check is explicit. Other fixtures must stay offline.
    if ProcessInfo.processInfo.environment["KANGAROO_CHECK_PBS_IMAGE"] == "1",
       url.scheme == "https", url.host == "www.pbs.org" { return }
    configuration.protocolClasses = [MediaResponseFixture.self]
  }

  /// Read-only check for local, self-contained bundles, including legacy files.
  func checkLocalMediaCards(_ session: Session) throws {
    func media(_ node: JSONValue) -> [JSONValue] {
      if MediaEditing.types.contains(node.type) { return [node] }
      return node.children.flatMap(media)
    }
    let expected = media(session.store.originalDocument)
    let cards = mediaViews.filter { MediaEditing.types.contains($0.node.type) }
    guard !expected.isEmpty, cards.count == expected.count,
      !session.dirty, !session.undo.canUndo, AttachmentSidebarContents(session).missing.isEmpty
    else { throw BundleFailure("Invalid media count, dirty session or missing references") }
    window.contentView?.layoutSubtreeIfNeeded()
    for (card, source) in zip(cards, expected) {
      guard card.node.type == source.type, card.node["attrs"] == source["attrs"],
        card.window === window, !card.isHiddenOrHasHiddenAncestor, !card.bounds.isEmpty,
        let url = card.url, FileManager.default.isReadableFile(atPath: url.path)
      else { throw BundleFailure("Media card did not retain its file or layout") }
      if card.isImage {
        card.loadPreviewIfNeeded()
        if card.imageView.image == nil { throw BundleFailure("Missing local image preview") }
      }
    }
    let counts = Dictionary(grouping: cards, by: { $0.node.type }).mapValues { $0.count }
    print("PASS native local cards:", cards.count, counts, "clean session, unchanged attributes and readable files")
  }

  private func checkLegacyMediaSession(root: URL, png: Data) throws {
    let url = root.appendingPathComponent("Legacy.kangaroo")
    let store = try BundleStore.create(at: url)
    let file: JSONValue = .object(["type": .string("kangarooAttachment"),
      "attrs": .object(["id": .string("legacy-file"), "href": .string("attachments/旧版.epub"),
        "label": .string("旧版.epub"), "width": .number(560)])])
    let image: JSONValue = .object(["type": .string("image"), "attrs": .object([
      "id": .string("legacy-image"), "src": .string("attachments/images/legacy.png")])])
    let legacy: JSONValue = .object(["type": .string("doc"), "content": .array([file, image].map {
      .object(["type": .string("paragraph"), "content": .array([$0])])
    })])
    try store.save(legacy, assets: ["attachments/旧版.epub": Data([1,2,3]), "attachments/images/legacy.png": png])
    let session = Session(try BundleStore(url: url))
    sessions = [session]
    activeIndex = 0
    render()
    try checkLocalMediaCards(session)
    guard session.document.children == [file, image, .paragraph()],
      try BundleStore(url: url).originalDocument == legacy else { throw BundleFailure("Opening changed legacy content") }
    var edit = session.document
    edit.replace(at: [2], with: .paragraph("after"))
    change(edit, session: session, rerender: true)
    session.undo.undo()
    try checkLocalMediaCards(session)
    session.undo.redo()
    guard session.dirty, try saveSession(session), !session.dirty else { throw BundleFailure("Legacy save failed") }
    let reopened = Session(try BundleStore(url: url))
    sessions = [reopened]
    render()
    guard reopened.document == edit, reopened.store.originalDocument == edit
    else { throw BundleFailure("Reopening changed media or text") }
    try checkLocalMediaCards(reopened)
    let imageBoard = NSPasteboard.withUniqueName()
    defer { imageBoard.releaseGlobally() }
    selectMedia([1])
    guard copyDocumentSelection(to: imageBoard), imageBoard.data(forType: .png) == png,
      imageBoard.string(forType: .string) == "legacy.png", imageBoard.string(forType: .fileURL) != nil,
      canPasteAttachmentCopy(from: imageBoard) else { throw BundleFailure("Missing image clipboard formats") }
    let remote = "https://example.invalid/replacement.png"
    try editAttachmentLink(at: [1], name: "新图片", reference: remote, session: reopened)
    let revised = reopened.document.children[1]["attrs"]
    guard revised["src"].string == remote, revised["alt"].string == "新图片",
      revised["href"] == .null else { throw BundleFailure("Incorrect image link fields") }
    reopened.undo.undo()
    guard reopened.document == edit else { throw BundleFailure("Image link undo failed") }
    print("PASS native image clipboard: PNG, filename, file URL and document slice")
    print("PASS legacy media: open, edit, undo, redo, save and reopen")
  }

  func mediaEditorChecks() throws {
    let previousPreferences = tabPreferences
    let suite = "kangaroo.media.checks." + UUID().uuidString
    tabPreferences = UserDefaults(suiteName: suite)!
    defer {
      tabPreferences.removePersistentDomain(forName: suite)
      tabPreferences = previousPreferences
    }
    let previousSessions = sessions
    let previousIndex = activeIndex
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "kangaroo-media-ui-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let clipboard = NSPasteboard.withUniqueName()
    defer {
      clipboard.releaseGlobally()
      mediaPreview?.close()
      mediaPreview = nil
      sessions = previousSessions
      activeIndex = previousIndex
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Media editor check failed: " + label) }
    }
    func wait(_ label: String, until ready: () -> Bool) throws {
      let end = Date().addingTimeInterval(8)
      while !ready() && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
      try check(ready(), label)
    }
    let pdfURL = root.appendingPathComponent("Native PDF.pdf")
    var pageRect = CGRect(x: 0, y: 0, width: 600, height: 400)
    let context = CGContext(pdfURL as CFURL, mediaBox: &pageRect, nil)!
    for page in 1...2 {
      context.beginPDFPage(nil)
      context.setFillColor(NSColor.white.cgColor)
      context.fill(pageRect)
      context.setFillColor(NSColor.systemGreen.cgColor)
      context.fill(CGRect(x: 30, y: 200, width: 540, height: 150))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
      NSAttributedString(
        string: "Native PDF — page \(page)",
        attributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black]
      ).draw(at: NSPoint(x: 40, y: 140))
      NSGraphicsContext.restoreGraphicsState()
      context.endPDFPage()
    }
    context.closePDF()
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 160, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 1280,
      bitsPerPixel: 32)!
    let pixels = bitmap.bitmapData!
    for y in 0..<160 {
      for x in 0..<320 {
        let offset = y * bitmap.bytesPerRow + x * 4
        pixels[offset] = 40
        pixels[offset + 1] = x < 160 ? 150 : 85
        pixels[offset + 2] = x < 160 ? 90 : 180
        pixels[offset + 3] = 255
      }
    }
    let png = bitmap.representation(using: .png, properties: [:])!
    try checkLegacyMediaSession(root: root, png: png)
    let movie = root.appendingPathComponent("Native Movie.mov")
    try makeMediaCheckMovie(movie)
    let store = try BundleStore.create(at: root.appendingPathComponent("Preview.kangaroo"))
    let session = Session(store)
    sessions = [session]
    activeIndex = 0
    let remote = "https://example.invalid/picture"
    MediaResponseFixture.image = png
    defer { MediaResponseFixture.image = nil; MediaResponseFixture.retrySucceeds = false }
    let retryURL = "https://example.invalid/retry"
    session.document = try MarkdownImport.parse("![one](\(remote))\n\n![two](\(remote))\n\n![retry](\(retryURL))")
    let pasted = session.document
    render()
    restoreSelection(EditorSelection(path: [3], range: NSRange(location: 0, length: 0)))
    let editor = focused
    let firstImage = mediaViews[0]
    refreshViewport()
    try check(session.remoteImageLoads.count == 2 && firstImage.openButton.isHidden
      && RemoteMedia.address("file:///tmp/image") == nil, "load visible images once per address")
    try wait("automatic downloads finish") { session.remoteImageLoads.isEmpty }
    try check(firstImage === mediaViews[0] && editor === focused && firstImage.thumbnailLoaded
      && mediaViews[1].url == firstImage.url && mediaViews[1].thumbnailLoaded && session.document == pasted,
      "duplicate images load in place without changing the editor or document")
    try check(!mediaViews[2].openButton.isHidden && mediaViews[2].openButton.isEnabled
      && session.remoteImageErrors[retryURL] != nil, "failed image offers retry")
    MediaResponseFixture.retrySucceeds = true
    mediaViews[2].openButton.performClick(nil)
    try wait("retry loads image") { self.mediaViews[2].thumbnailLoaded }
    try check(session.remoteImageErrors.isEmpty && session.stagedAssets.isEmpty, "retry remains preview only")
    print("PASS automatic remote images, request sharing, failure and retry, unchanged editor")
    for path in ["small", "too-large"] {
      let config = URLSessionConfiguration.ephemeral
      config.protocolClasses = [MediaResponseFixture.self]
      var received: Result<Data, Error>?
      let loader = RemoteMedia(URL(string: "https://example.invalid/" + path)!, configuration: config) {
        received = $0
      }
      try wait("remote request completion") { received != nil }
      let bytes = try? received?.get()
      try check(path == "small" ? bytes == Data([1,2,3,4]) : bytes == nil, "remote size and chunk handling")
      withExtendedLifetime(loader) {}
    }
    render()
    try check(mediaViews.first?.thumbnailLoaded == true && session.stagedAssets.isEmpty
      && (try NativeExportSnapshot(session).imageBytes(remote)) == png, "remote cache and PDF bytes")
    try check(try NativeExportSnapshot(session).html().contains(png.base64EncodedString()), "remote image embedded")
    let cachedImage = session.document.children[0]
    let other = Session(try BundleStore.create(at: root.appendingPathComponent("ImageDownloads.kangaroo")))
    let backgroundURL = remote + "?tab=other"
    other.document = try MarkdownImport.parse("![background](\(backgroundURL))")
    sessions.append(other)
    activateSession(other)
    refreshViewport()
    try check(other.remoteImageLoads[backgroundURL] != nil, "opening a note starts its image request")
    activateSession(session)
    let activeCards = mediaViews
    try wait("inactive note finishes its preview") { other.remoteImageLoads.isEmpty }
    try check(other.remotePreviews[backgroundURL] != nil && session.remotePreviews[backgroundURL] == nil
      && mediaViews.first === activeCards.first && session.document == pasted, "tab switch isolates downloads")
    activateSession(other)
    try check(mediaViews.first?.thumbnailLoaded == true && other.remoteImageLoads.isEmpty, "switching back uses cache")
    activateSession(session)
    sessions.removeLast()
    other.releaseEditorResources()
    session.document = .object(["type": .string("doc"), "content": .array([
      .object(["type": .string("kangarooPdf"), "attrs": .object(["href": .string("https://example.invalid/file.pdf")])]),
      .paragraph()])])
    render()
    refreshViewport()
    try check(mediaViews.first?.isRemote == true && mediaViews.first?.remoteDownload == nil
      && session.remoteImageLoads.isEmpty, "remote PDFs stay manual")
    print("PASS automatic images across tabs, cached return, manual remote PDFs")
    let cards = (0..<15).map { index -> JSONValue in
      var card = cachedImage
      card["attrs"]["id"] = .string("large-\(index)")
      return card
    }
    session.document = .object(["type": .string("doc"), "content": .array(cards)])
    render()
    try check(mediaViews.last?.previewDeferred == true, "offscreen images defer decoding")
    selectMedia([14])
    try check(mediaViews.last?.thumbnailLoaded == true, "selection loads deferred card")
    session.document = .emptyDocument
    render()
    try insertAssets([
      ("Native PDF.pdf", try Data(contentsOf: pdfURL)), ("Native Image.png", png),
      ("Native Movie.mov", try Data(contentsOf: movie)),
    ])
    let initial = session.document
    window.contentView?.layoutSubtreeIfNeeded()
    try check(mediaViews.count == 3, "three compatible media cards")
    let drag = NSPasteboard.withUniqueName()
    defer { drag.releaseGlobally() }
    let sourceCard = mediaViews[1], targetCard = mediaViews[0]
    let savedTree = session.stagedTree
    let target = targetCard.convert(targetCard.bounds, to: nil)
    let hit = NSPoint(x: target.midX, y: target.maxY - 15)
    selectMedia(sourceCard.path)
    guard let item = sourceCard.dragPasteboardItem(), drag.writeObjects([item]),
      let urls = drag.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      urls.count == 1, let imageData = drag.data(forType: .tiff)
    else { throw BundleFailure("Missing file or image representation on media drag") }
    try check(try Data(contentsOf: urls[0]) == png && NSImage(data: imageData) != nil,
      "Finder receives the original staged file and image destinations can read the pixels")
    try check(!acceptAttachmentSidebarDrop(drag), "a card move cannot duplicate its file in the sidebar")
    print("PASS media drag provides one file URL and image data alongside the local move token.")
    try check(editorScroll.updateAssetDrag(drag, at: hit) == .move, "local media drag indicator")
    editorScroll.showInsertionIndicator(nil)
    try check(dropAssets(drag, at: hit), "reorder before PDF")
    let moved = session.document
    try check(moved.children[0] == sourceCard.node && moved.children[1] == targetCard.node
      && selectedMediaPath == [0] && session.stagedTree.files == savedTree.files, "exact nodes, selection and assets")
    try check(mediaViews[1] === targetCard && targetCard.path == [1], "moving an image keeps the PDF preview")
    try check(!dropAssets(drag, at: hit), "reject stale card after rerender")
    session.undo.undo()
    try check(session.document == initial && selectedMediaPath == sourceCard.path, "one undo restores media order")
    session.undo.redo()
    try check(session.document == moved && selectedMediaPath == [0], "redo restores moved media")
    session.undo.undo()
    clearMediaSelection()
    window.contentView?.layoutSubtreeIfNeeded()
    try check(try MediaEditing.move(initial, path: [0], to: 1) == nil, "ignore adjacent position")
    try check(try MediaEditing.move(initial, path: [0], to: 3)?.path == [2], "forward move remaps index")
    let cell: JSONValue = .object(["type":.string("tableCell"),"content":.array([sourceCard.node])])
    let row: JSONValue = .object(["type":.string("tableRow"),"content":.array([cell])])
    let table: JSONValue = .object(["type":.string("table"),"content":.array([row])])
    let nested: JSONValue = .object(["type":.string("doc"),"content":.array([table,.paragraph("abcd")])])
    let end = DocumentModel.contentSize(nested)
    let fromCell = try MediaEditing.move(nested, path: [0,0,0,0], to: end - 2)
    try check(fromCell?.path == [2] && fromCell?.document.node(at: [0,0,0,0]).type == "paragraph"
      && fromCell?.document.children[1] == .paragraph("abcd"), "leave valid table and preserve adjacent text")
    print("PASS native media reorder: move indicator, exact references, stale drag, undo/redo, block edges and table cells.")
    let pdf = mediaViews.first(where: { $0.kind == "pdf" })!
    let image = mediaViews.first(where: { $0.kind == "image" })!
    let video = mediaViews.first(where: { $0.kind == "video" })!
    try wait("PDFKit thumbnail loaded") { pdf.thumbnailLoaded }
    try check(
      pdf.imageView.image != nil && abs(pdf.aspect - 1.5) < 0.02, "PDF page orientation and aspect")
    window.contentView?.layoutSubtreeIfNeeded()
    let page = pdf.imageView.frame
    try check(abs(page.width - (pdf.bounds.width - 16.44)) < 0.55
      && abs(page.minY - 38.46) < 0.55
      && abs(pdf.bounds.height - (page.height + 39.46)) < 0.55,
      "PDF preview follows v3 header and shell insets without a footer")
    try check(pdf.detailLabel.stringValue == "PDF" && pdf.resizeHandle.isHidden && pdf.openButton.isHidden,
      "PDF inline header and unselected resize handle")
    try check(
      image.imageView.image != nil && abs(image.aspect - 2) < 0.02, "native image aspect ratio")
    try check(video.playerView?.player != nil, "AVPlayerView configured")
    guard let ring = pdf.pdfSelectionRing, let canvas = editorScroll.documentView else {
      throw BundleFailure("Missing PDF selection overlay")
    }
    let originalFrame = pdf.convert(pdf.bounds, to: canvas)
    try check(ring.superview === canvas && ring.isHidden, "unselected PDF has no visible ring")
    try check(abs(image.convert(image.bounds, to: canvas).minY - originalFrame.maxY - 7.2) < 0.6,
      "top-level PDF keeps its bottom margin before the next block")
    func checkRing() throws {
      window.contentView?.layoutSubtreeIfNeeded()
      let frame = pdf.convert(pdf.bounds, to: canvas)
      try check(!ring.isHidden && !pdf.resizeHandle.isHidden && ring.frame == frame.insetBy(dx: 0, dy: -4),
        "PDF ring extends four points above and below the current card")
      try check(ring.hitTest(NSPoint(x: frame.midX, y: frame.minY - 3)) == nil,
        "the selection ring does not intercept clicks")
      let handle = pdf.resizeHandle.frame
      let outer = NSPoint(x: handle.midX, y: handle.midY + 5)
      try check(outer.y > frame.maxY && canvas.hitTest(canvas.convert(outer, to: canvas.superview)) === pdf.resizeHandle,
        "outer half of PDF handle receives drags above the ring")
    }
    selectMedia(pdf.path)
    try checkRing()
    try check(pdf.convert(pdf.bounds, to: canvas) == originalFrame, "PDF selection preserves layout")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-pdf-selected.png")
    try check(
      selectedMediaPath == pdf.path && pdf.selected && window.firstResponder === pdf,
      "media node focus and highlight")
    try check(copyDocumentSelection(to: clipboard), "media-only clipboard copy")
    let before = selection()
    pdf.resizeHandle.begin?()
    pdf.resizeHandle.drag?(-140)
    pdf.resizeHandle.end?()
    try checkRing()
    let width = session.document.node(at: pdf.path)["attrs"]["width"].int
    try check(width >= 260 && width < 560, "resize commits bounded original width attribute")
    try check(selectedMediaPath == before?.mediaPath, "resize retains selection")
    session.undo.undo()
    try check(ring.superview == nil && pdf.resizeHandle.superview == nil, "undo removes stale PDF overlays")
    try check(
      session.document == initial && selectedMediaPath == pdf.path,
      "resize undo restores node selection")
    pdf.onResize?(999)
    try check(session.document == initial, "stale resize callbacks cannot change a new view")
    session.undo.redo()
    try check(session.document.node(at: pdf.path)["attrs"]["width"].int == width, "resize redo")
    try check(copyDocumentSelection(to: clipboard, cut: true), "cut selected media")
    try check(
      !session.document.children.contains { $0.type == "kangarooPdf" },
      "cut removes media reference")
    session.undo.undo()
    try check(selectedMediaPath == pdf.path, "cut undo restores media focus")
    let beforeTyping = session.document
    let cancelling = beginMediaTyping()!
    cancelling.setMarkedText(
      "ni", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    focused!.cancelOperation(nil)
    try check(
      session.document == beforeTyping && selectedMediaPath == pdf.path
        && pendingComposition == nil, "cancelled composition restores selected media")
    let typing = beginMediaTyping()!
    typing.setMarkedText(
      "ni", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    focused!.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(
      session.document.children[0].type == "paragraph"
        && DocumentModel.plainText([session.document.children[0]]) == "你",
      "native composition replaces media node")
    session.undo.undo()
    try check(
      session.document == beforeTyping && selectedMediaPath == pdf.path,
      "media typing is one undo with restored focus")
    paragraphAfterMedia()
    try check(
      focused?.nodePath == [1] && session.document.children[1].type == "paragraph",
      "Enter inserts paragraph after media")
    focused!.moveLeft(nil)
    try check(selectedMediaPath == [0], "left arrow selects adjacent media")
    moveFromMedia(forward: true, extending: false)
    try check(focused?.nodePath == [1], "arrow leaves media into adjacent paragraph")
    focused!.deleteBackward(nil)
    try check(selectedMediaPath == [0], "Backspace selects preceding media without merging text")
    selectEntireDocument()
    try check(
      mediaViews.allSatisfy { $0.rangeSelected }, "full document selection highlights all media")
    let rangeRing = mediaViews.first { $0.kind == "pdf" }?.pdfSelectionRing
    try check(rangeRing?.isHidden == false, "range selection shows the PDF ring")
    clearDocumentSelection()
    try check(rangeRing?.isHidden == true, "clearing the range hides the PDF ring")
    // A document containing only media must still support copy, delete, select-all and undo.
    session.document = .object(["type": .string("doc"), "content": .array([initial.children[1]])])
    render()
    try check(session.document.children == [initial.children[1], .paragraph()], "image has a trailing editable paragraph")
    selectMedia([0])
    moveFromMedia(forward: false, extending: false)
    try check(formulaGap == FormulaGap(path: [0], after: false) && activeDocumentRange()?.head == 0, "image gap")
    selectEntireDocument()
    try check(documentSelection != nil && focused?.nodePath == [1] && mediaViews[0].rangeSelected,
      "all-media selection includes image and trailing paragraph")
    try check(replaceDocumentSelection(with: ""), "delete all-media document")
    try check(session.document == .emptyDocument, "deleting sole media leaves editable paragraph")
    session.undo.undo()
    try check(
      session.document.children == [initial.children[1], .paragraph()],
      "all-media undo")
    session.document = initial
    session.undo.removeAllActions()
    render()
    let liveVideo = mediaViews.first(where: { $0.kind == "video" })!
    try wait("native movie is decodable") {
      liveVideo.playerView?.player?.currentItem?.status != .unknown
    }
    try check(
      liveVideo.playerView?.player?.currentItem?.status == .readyToPlay, "native movie ready")
    liveVideo.playerView?.player?.isMuted = true
    liveVideo.playerView?.player?.play()
    try wait("video frames advance") {
      (liveVideo.playerView?.player?.currentTime().seconds ?? 0) > 0
    }
    let playing = liveVideo.playerView!.player!
    let blank = try newUntitledDocument()
    let leftAt = playing.currentTime().seconds
    try check(playing.rate > 0, "opening a new tab must not pause the video")
    try wait("video advances in the background") { playing.currentTime().seconds > leftAt + 0.2 }
    activateSession(session)
    func displayedVideo() -> AVPlayer? { mediaViews.first { $0.kind == "video" }?.playerView?.player }
    try check(displayedVideo() === playing && playing.rate > 0 && playing.isMuted,
      "a rebuilt editor reconnects to the playing draft")
    playing.pause()
    activateSession(blank)
    activateSession(session)
    try check(playing.rate == 0 && displayedVideo()?.rate == 0, "manual pause survives a round trip")
    try check(try closeSessions([blank]), "close temporary tab")
    render()
    let previewPDF = mediaViews.first(where: { $0.kind == "pdf" })!
    previewPDF.onOpen?()
    try check(mediaPreview?.pdfView?.document?.pageCount == 2, "PDFKit reader opens all pages")
    try check(
      mediaPreview?.pdfView?.document?.string?.contains("Native PDF") == true,
      "PDF reader retains text")
    mediaPreview?.nextPage()
    try check(mediaPreview?.pageLabel.stringValue == "2 / 2", "PDF reader pagination")
    mediaPreview?.previousPage()
    mediaPreview?.zoomIn()
    mediaPreview?.fitPage()
    try check(mediaPreview?.pageLabel.stringValue == "1 / 2", "PDF reader navigation")
    mediaPreview?.window?.contentView?.layoutSubtreeIfNeeded()
    try check(
      (mediaPreview?.pdfView?.scaleFactor ?? 100) < 3, "PDF reader fits page within viewport")
    try mediaScreenshot(
      mediaPreview!.window!.contentView!, path: "/private/tmp/kangaroo-native-pdf-reader.png")
    mediaPreview?.close()
    mediaPreview = nil
    if let officePath = ProcessInfo.processInfo.environment["KANGAROO_NATIVE_OFFICE_FIXTURE"] {
      let office = try MediaPreviewController(
        url: URL(fileURLWithPath: officePath), title: "原生 Office 预览", session: session)
      mediaPreview = office
      office.showWindow(nil)
      try check(
        office.quickLookView?.previewItem.previewItemURL == URL(fileURLWithPath: officePath),
        "Office delegated to native Quick Look")
      RunLoop.current.run(until: Date().addingTimeInterval(2))
      office.window?.contentView?.layoutSubtreeIfNeeded()
      try mediaScreenshot(
        office.window!.contentView!, path: "/private/tmp/kangaroo-native-office-preview.png")
      office.close()
      mediaPreview = nil
    }
    window.makeKeyAndOrderFront(nil)
    try wait("final PDF thumbnail loaded") {
      mediaViews.first(where: { $0.kind == "pdf" })?.thumbnailLoaded == true
    }
    window.contentView?.layoutSubtreeIfNeeded()
    try check(
      formatTools?.arrangedSubviews.first.map { $0.visibleRect.height > 25 } == true,
      "toolbar remains visible beside tall media")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-media.png")
    try store.save(session.document, assets: session.stagedAssets)
    try check(
      try BundleStore(url: store.url).originalDocument == session.document, "media save/reopen")
    if let output = ProcessInfo.processInfo.environment["KANGAROO_NATIVE_MEDIA_FIXTURE"] {
      try FileManager.default.copyItem(at: store.url, to: URL(fileURLWithPath: output))
    }
    let saved = Session(try BundleStore(url: store.url))
    sessions = [saved]
    render()
    let savedCard = mediaViews.first { $0.kind == "video" }!
    let player = savedCard.playerView!.player!
    player.isMuted = true
    player.play()
    try wait("saved movie starts") { player.currentTime().seconds > 0 }
    let otherStore = try BundleStore.create(at: root.appendingPathComponent("Other.kangaroo"))
    open(otherStore.url)
    guard let other = current, other !== saved else { throw BundleFailure("Failed to open second note") }
    try check(player.rate > 0, "parking an editor keeps playback running")
    activateSession(saved)
    try check(mediaViews.contains { $0 === savedCard } && displayedVideo() === player && player.rate > 0,
      "cached editor reconnects to the same player")
    activateSession(other)
    try newUntitledDocument()
    try newUntitledDocument()
    try check(!recentEditors.contains { $0.id == saved.tabID }, "evict saved editor")
    let evictedAt = player.currentTime().seconds
    try wait("evicted video advances") { player.currentTime().seconds > evictedAt + 0.2 }
    activateSession(saved)
    try check(displayedVideo() === player && player.rate > 0, "player survives editor eviction")
    try check(try closeSessions([other]) && displayedVideo() === player && player.rate > 0,
      "closing a different tab keeps playback running")
    activateSession(sessions.last!)
    try check(try closeSessions([saved]) && player.rate == 0, "closing a background tab stops its video")
    open(store.url)
    guard let reopened = current, let ending = displayedVideo() else { throw BundleFailure("Missing reopened video") }
    ending.isMuted = true
    ending.currentItem?.forwardPlaybackEndTime = CMTime(seconds: 1.5, preferredTimescale: 600)
    ending.play()
    try wait("short playback starts") { ending.currentTime().seconds > 0 }
    activateSession(sessions[0])
    try check(!reopened.backgroundVideos.isEmpty, "short playback detached")
    try wait("background playback releases at end") { reopened.backgroundVideos.isEmpty && ending.rate == 0 }
    activateSession(reopened)
    // Finished videos return to lazy loading, including cards outside the viewport.
    mediaViews.first { $0.kind == "video" }?.loadPreviewIfNeeded()
    guard let replaced = displayedVideo(), let originalURL = savedCard.url else {
      throw BundleFailure("Missing replacement test video")
    }
    replaced.isMuted = true
    replaced.play()
    try wait("video starts before file replacement") { replaced.currentTime().seconds > 0 }
    activateSession(sessions[0])
    try Data(contentsOf: movie).write(to: originalURL, options: .atomic)
    activateSession(reopened)
    mediaViews.first { $0.kind == "video" }?.loadPreviewIfNeeded()
    try check(replaced.rate == 0 && displayedVideo() !== replaced && displayedVideo()?.rate == 0
      && reopened.backgroundVideos.isEmpty,
      "a replacement at the same path never inherits playback")
    try check(try closeSessions(sessions), "close video test tabs")
    sessions = [session]
    activeIndex = 0
    render()
    print("PASS video tab playback, manual pause, editor eviction and background close")
    let pdfNode = initial.children[0]
    let rotatedURL = root.appendingPathComponent("Rotated.pdf")
    let rotatedDocument = PDFDocument(url: pdfURL)!
    rotatedDocument.page(at: 0)!.rotation = 90
    try check(rotatedDocument.write(to: rotatedURL), "rotated PDF fixture")
    let rotatedCard = NativeMediaCard(node: pdfNode, path: [0], url: rotatedURL, editable: true)
    try wait("rotated PDF thumbnail") { rotatedCard.thumbnailLoaded }
    try check(
      abs(rotatedCard.aspect - 2 / 3) < 0.02 && rotatedCard.imageView.image != nil,
      "rotated page aspect preserved")
    let lockedURL = root.appendingPathComponent("Locked.pdf")
    try check(
      PDFDocument(url: pdfURL)!.write(
        to: lockedURL,
        withOptions: [
          .ownerPasswordOption: "native-test-owner", .userPasswordOption: "native-test-user",
        ]), "encrypted PDF fixture")
    let lockedCard = NativeMediaCard(node: pdfNode, path: [0], url: lockedURL, editable: true)
    try wait("encrypted PDF status") { lockedCard.thumbnailLoaded }
    try check(
      lockedCard.imageView.image == nil && lockedCard.messageLabel.stringValue == lockedCard.titleLabel.stringValue
        && lockedCard.messageLabel.toolTip?.contains("加密") == true,
      "encrypted PDF has explicit state")
    let lockedReader = try MediaPreviewController(
      url: lockedURL, title: "Encrypted test", session: session)
    try check(!lockedReader.unlockPDF("incorrect"), "wrong PDF password rejected")
    try check(
      lockedReader.unlockPDF("native-test-user") && lockedReader.pdfView?.document?.pageCount == 2,
      "encrypted PDF unlocks in memory")
    try check(PDFDocument(url: lockedURL)?.isLocked == true, "preview never rewrites encryption")
    lockedReader.close()
    let corruptURL = root.appendingPathComponent("Broken.pdf")
    try Data("not a PDF".utf8).write(to: corruptURL)
    let corrupt = NativeMediaCard(node: pdfNode, path: [0], url: corruptURL, editable: false)
    try wait("invalid PDF fallback") { corrupt.thumbnailLoaded }
    try check(
      corrupt.imageView.image == nil && !corrupt.messageLabel.stringValue.isEmpty,
      "broken PDF remains a visible card")
    try check(corrupt.resizeHandle.isHidden, "read-only media cannot resize")
    let missing = NativeMediaCard(
      node: pdfNode, path: [0], url: root.appendingPathComponent("missing.pdf"), editable: true)
    try check(
      !missing.openButton.isEnabled && missing.messageLabel.stringValue == missing.titleLabel.stringValue
        && missing.messageLabel.toolTip?.contains("丢失") == true,
      "missing files are explicit without mutating nodes")
    let wavURL = root.appendingPathComponent("Silent.wav")
    var wav = Data("RIFF".utf8)
    func le(_ value: UInt32, count: Int = 4) -> Data {
      Data((0..<count).map { UInt8((value >> (8 * $0)) & 255) })
    }
    wav.append(le(32036))
    wav.append(Data("WAVEfmt ".utf8))
    wav.append(le(16))
    wav.append(le(1, count: 2))
    wav.append(le(1, count: 2))
    wav.append(le(8000))
    wav.append(le(16000))
    wav.append(le(2, count: 2))
    wav.append(le(16, count: 2))
    wav.append(Data("data".utf8))
    wav.append(le(32000))
    wav.append(Data(repeating: 0, count: 32000))
    try wav.write(to: wavURL)
    let audio = NativeMediaCard(
      node: .object(["type": .string("kangarooAttachment")]), path: [0], url: wavURL, editable: true
    )
    try wait("native audio decodes") { audio.playerView?.player?.currentItem?.status != .unknown }
    try check(
      audio.kind == "audio" && audio.playerView?.player?.currentItem?.status == .readyToPlay,
      "generic audio attachment gets native controls")
    audio.stop()
    print(
      "PASS native media: PDF thumbnail/text/pages, image ratio, video decode/playback/cleanup, selection/copy/cut/undo, Enter/arrows, resize and save/reopen"
    )
  }
  func mediaScreenshot(_ view: NSView, path: String) throws {
    let path = ProcessInfo.processInfo.environment["KANGAROO_SMOKE_SCREENSHOTS"].map {
      URL(fileURLWithPath: $0).appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent).path
    } ?? path
    view.window?.displayIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    if let window = view.window {
      let capture = Process()
      capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
      capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), path]
      capture.standardError = FileHandle.nullDevice
      try capture.run()
      capture.waitUntilExit()
      if capture.terminationStatus == 0 { return }
    }
    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
  }
  private func makeMediaCheckMovie(_ url: URL) throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 48,
      ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 48,
      ])
    writer.add(input)
    guard writer.startWriting() else {
      throw writer.error ?? BundleFailure("Cannot create movie fixture")
    }
    writer.startSession(atSourceTime: .zero)
    for index in 0..<180 {
      let deadline = Date().addingTimeInterval(5)
      while !input.isReadyForMoreMediaData && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
      }
      var buffer: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
      guard let buffer else { throw BundleFailure("Cannot create video frame") }
      CVPixelBufferLockBaseAddress(buffer, [])
      let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
      for pixel in stride(from: 0, to: CVPixelBufferGetDataSize(buffer), by: 4) {
        base[pixel] = 255
        base[pixel + 1] = UInt8(truncatingIfNeeded: index * 15)
        base[pixel + 2] = 170
        base[pixel + 3] = 80
      }
      CVPixelBufferUnlockBaseAddress(buffer, [])
      guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: 6))
      else { throw writer.error ?? BundleFailure("Cannot encode movie frame") }
    }
    input.markAsFinished()
    writer.finishWriting {}
    let deadline = Date().addingTimeInterval(5)
    while writer.status == .writing && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard writer.status == .completed else {
      throw writer.error ?? BundleFailure("Movie fixture did not finish")
    }
  }
}
