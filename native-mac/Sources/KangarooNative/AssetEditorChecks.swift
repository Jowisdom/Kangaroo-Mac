import AppKit
import KangarooCore

extension NativeApp {
  func assetEditorChecks() throws {
    try attachmentCopyPasteChecks()
    let originalSessions = sessions
    let originalIndex = activeIndex
    let attachmentPaneWasOpen = attachmentPane.superview != nil
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "kangaroo-assets-ui-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    if !attachmentPaneWasOpen { attachmentPaneButton?.performClick(nil) }
    let pasteboard = NSPasteboard.withUniqueName()
    defer {
      pasteboard.releaseGlobally()
      sessions = originalSessions
      activeIndex = originalIndex
      render()
      if !attachmentPaneWasOpen { attachmentPaneButton?.performClick(nil) }
      try? FileManager.default.removeItem(at: directory)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Asset editor check failed: " + label) }
    }
    let source = Session(
      try BundleStore.create(at: directory.appendingPathComponent("source.kangaroo")))
    let target = Session(
      try BundleStore.create(at: directory.appendingPathComponent("target.kangaroo")))
    sessions = [source, target]
    activeIndex = 0
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    let bytes = Data([0, 255, 13, 10, 1])
    try insertAssets([("报告 100%.bin", bytes)])
    let inserted = source.document
    let staged = source.stagedAssets
    try check(
      staged.count == 1 && inserted.children.first?.type == "kangarooAttachment",
      "native file insertion")
    let sourcePath = staged.keys.first!
    try check(sourcePath == "attachments/报告 100%.bin", "file import preserves readable basename")
    try check(
      !FileManager.default.fileExists(
        atPath: source.store.url.appendingPathComponent(sourcePath).path),
      "import is staged until save")
    try check(focused?.nodePath == [1], "caret follows inserted file")
    source.undo.undo()
    try check(
      source.document == .emptyDocument && source.stagedAssets.isEmpty,
      "undo restores document and staged assets together")
    source.undo.redo()
    try check(
      source.document == inserted && source.stagedAssets == staged,
      "redo restores exact attachment bytes")
    let preview = try assetURL(inserted.children[0]["attrs"]["href"].string, session: source)
    try check(try Data(contentsOf: preview) == bytes, "staged asset has native preview URL")
    selectEntireDocument()
    try check(copyDocumentSelection(to: pasteboard), "capture unsaved attachment on rich clipboard")
    restoreSelection(EditorSelection(path: [1], range: NSRange(location: 0, length: 0)))
    try check(pasteDocument(from: pasteboard), "same-document attachment copy")
    let media = source.document.children.filter { $0.type == "kangarooAttachment" }
    try check(
      media.count == 2 && media[0]["attrs"]["id"] != media[1]["attrs"]["id"],
      "duplicate media gets independent node ID")
    try check(source.stagedAssets == staged, "same-document copy reuses original file")
    source.undo.undo()
    try check(source.document == inserted, "duplicate attachment undo")
    activeIndex = 1
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    try check(pasteDocument(from: pasteboard), "cross-document attachment paste")
    try check(
      target.stagedAssets.count == 1 && target.stagedAssets.keys.first! == sourcePath
        && target.store.url != source.store.url,
      "foreign attachment keeps its basename in an independent bundle")
    try check(target.stagedAssets.values.first == bytes, "clipboard carries exact file bytes")
    let targetDoc = target.document
    let targetAssets = target.stagedAssets
    target.undo.undo()
    try check(
      target.document == .emptyDocument && target.stagedAssets.isEmpty,
      "cross-document paste is one undo")
    target.undo.redo()
    try check(
      target.document == targetDoc && target.stagedAssets == targetAssets, "paste redo is lossless")
    try target.store.save(target.document, assets: target.stagedAssets)
    let reopened = try BundleStore(url: target.store.url)
    try check(
      reopened.originalDocument == target.document && reopened.warning == nil,
      "saved copied attachment reopens")
    let copiedPath = target.stagedAssets.keys.first!
    try check(
      try Data(contentsOf: target.store.url.appendingPathComponent(copiedPath)) == bytes,
      "asset bytes saved beside JSON")
    // File paste and drag use the same transaction, without touching the system clipboard.
    let file = directory.appendingPathComponent("同名文件.bin")
    try bytes.write(to: file)
    pasteboard.clearContents()
    pasteboard.writeObjects([file as NSURL])
    try check(importPasteboardAssets(pasteboard), "Finder file URL paste")
    let beforeDrop = target.stagedAssets.count
    window.contentView?.layoutSubtreeIfNeeded()
    let point = textViews.last!.convert(NSPoint(x: 1, y: 1), to: nil)
    try check(dropAssets(pasteboard, at: point), "file drop callback")
    try check(target.stagedAssets.count == beforeDrop + 1, "same-name drop avoids overwrite")
    try check(
      target.stagedTree.files["attachments/同名文件.bin"] == bytes
        && target.stagedTree.files["attachments/同名文件-01.bin"] == bytes,
      "repeated file import uses original -01 collision suffix")
    let names = target.document.children.filter { $0.type == "kangarooAttachment" }.map {
      $0["attrs"]["label"].string
    }
    try check(
      names.contains("同名文件-01.bin"), "visible attachment label matches actual collision filename")
    window.contentView?.layoutSubtreeIfNeeded()
    let sidebarWidthBeforeImages = attachments.bounds.width
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32)!
    bitmap.setColor(NSColor(deviceRed: 0, green: 1, blue: 0, alpha: 1), atX: 0, y: 0)
    let png = bitmap.representation(using: .png, properties: [:])!
    let clipboard = NSPasteboard.editorClipboard
    clipboard.clearContents()
    clipboard.setData(png, forType: .png)
    let paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    try check(focused?.validateMenuItem(paste) == true, "image-only paste enabled in text editor")
    try check(window.firstResponder === focused, "editor has keyboard focus")
    try check(NSApp.target(forAction: #selector(NSText.paste(_:))) as? BlockTextView === focused,
      "paste targets the active text block")
    let existingCard = mediaViews.first
    guard let shortcut = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "v", charactersIgnoringModifiers: "v",
      isARepeat: false, keyCode: 9) else { throw BundleFailure("Missing paste shortcut") }
    try check(NSApp.mainMenu?.performKeyEquivalent(with: shortcut) == true, "Cmd+V handles a PNG")
    try check(mediaViews.contains { $0 === existingCard }, "image paste keeps existing cards")
    try check(
      target.document.children.contains { $0.type == "image" },
      "image inserted as compatible media node")
    let pastedImage = target.document.children.first { $0.type == "image" }!
    let imagePath = try DocumentAssets.relativePath(pastedImage["attrs"]["src"].string)!
    try check(
      imagePath.range(
        of: #"^attachments/images/image-[0-9]{8}-[0-9]{6}Z-[a-f0-9]{12}\.png$"#,
        options: .regularExpression) != nil,
      "clipboard image uses original images folder and timestamp nonce")
    try check(target.stagedTree.files[imagePath] == png, "clipboard PNG bytes remain unchanged")
    let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!
    clipboard.clearContents()
    clipboard.setData(jpeg, forType: .init("public.jpeg"))
    clipboard.setString("<img src='https://example.invalid/remote.jpg'>", forType: .html)
    clipboard.setString("https://example.invalid/remote.jpg", forType: .string)
    let beforeJPEGFiles = target.stagedTree.files.count
    let beforeJPEG = target.document
    focused?.paste(paste)
    try check(target.stagedTree.files.count == beforeJPEGFiles + 1, "browser bitmap takes precedence over HTML")
    guard let image = mediaViews.first(where: { $0.kind == "image" && $0.attachmentPath != imagePath }) else {
      throw BundleFailure("Missing pasted JPEG")
    }
    selectMedia(image.path)
    deleteMedia()
    try check(mediaViews.contains { $0 === existingCard }, "image deletion keeps existing cards")
    target.undo.undo()
    target.undo.undo()
    try check(target.document == beforeJPEG, "undo image removal and paste")
    clipboard.clearContents()
    clipboard.setData(bitmap.tiffRepresentation!, forType: .tiff)
    try check(NSApp.mainMenu?.performKeyEquivalent(with: shortcut) == true
      && target.stagedTree.files.count == beforeJPEGFiles + 1, "Cmd+V handles a TIFF")
    target.undo.undo()
    try check(target.document == beforeJPEG, "undo TIFF paste")
    clipboard.clearContents()
    let externalImage = directory.appendingPathComponent("外部照片.jpg")
    try jpeg.write(to: externalImage)
    let beforeImages = Set(target.stagedTree.files.keys)
    try importFiles([externalImage])
    let importedImagePath = Set(target.stagedTree.files.keys).subtracting(beforeImages).first!
    try check(
      importedImagePath.hasPrefix("attachments/images/image-")
        && importedImagePath.hasSuffix(".png")
        && target.stagedTree.files[importedImagePath] == jpeg,
      "external image matches old saveImage naming and preserves original buffer")
    try target.store.save(target.document, assets: target.stagedAssets)
    target.markAssetsCommitted(target.stagedTree, document: target.document)
    let beforeReuse = target.stagedTree
    try importFiles([target.store.url.appendingPathComponent(importedImagePath)])
    try check(target.stagedTree == beforeReuse, "same-bundle image import reuses existing file")
    try check(
      !attachmentRows.contains { $0.entry?.path == imagePath },
      "the image resource bucket stays out of the attachment sidebar")
    window.contentView?.layoutSubtreeIfNeeded()
    try check(
      abs(attachments.bounds.width - sidebarWidthBeforeImages) < 1,
      "long image names do not expand sidebar or squeeze editor")
    let imageCard = mediaViews.first {
      target.document.node(at: $0.path)["attrs"]["src"].string == DocumentAssets.encodedPath(imagePath)
    }!
    imageCard.renameFile()
    guard let nameEditor = attachmentNameEditor, let fieldEditor = nameEditor.field.currentEditor() as? NSTextView else {
      throw BundleFailure("Asset editor check failed: saved nested image can be renamed inline")
    }
    _ = nameEditor.control(
      nameEditor.field,
      textView: fieldEditor,
      doCommandBy: #selector(NSResponder.cancelOperation(_:)))

    try target.store.save(target.document, assets: target.stagedAssets)
    try check(
      try BundleStore(url: target.store.url).warning == nil,
      "multiple imported assets commit consistently")
    try check(
      AttachmentSidebarContents(target).referenced.first(where: { $0.path == copiedPath })?.title == "报告 100%.bin",
      "sidebar uses user filename")
    window.contentView?.layoutSubtreeIfNeeded()
    let view = window.contentView!
    let snapshot = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: snapshot)
    try snapshot.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "/private/tmp/kangaroo-native-assets.png"))
    if let output = ProcessInfo.processInfo.environment["KANGAROO_NATIVE_ASSET_FIXTURE"] {
      try FileManager.default.copyItem(at: target.store.url, to: URL(fileURLWithPath: output))
    }
    print(
      "PASS native assets: unsaved clipboard bytes, cross-document paste, file/image import, file drop callback, independent paths, undo/redo, staged preview and save/reopen"
    )
  }
}
