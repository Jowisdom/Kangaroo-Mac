import AppKit
import KangarooCore

extension NativeApp {
  func directoryEditorChecks() throws {
    let previous = sessions
    let previousIndex = activeIndex
    let previousHandler = linkSystemActionHandler
    let previousCheckpoint = assetImportCheckpoint
    let previousAutomatic = automaticSavingEnabled
    automaticSavingEnabled = false
    cancelAutomaticSaveTimer()
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("native-directory-" + UUID().uuidString)
    let pasteboard = NSPasteboard.withUniqueName()
    var gates: [DispatchSemaphore] = []
    defer {
      gates.forEach { $0.signal() }
      assetImportController?.cancel()
      let deadline = Date().addingTimeInterval(5)
      while assetImportController != nil && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
      }
      sessions.forEach { $0.undo.removeAllActions() }
      sessions = previous
      activeIndex = previousIndex
      linkSystemActionHandler = previousHandler
      assetImportCheckpoint = previousCheckpoint
      automaticSavingEnabled = previousAutomatic
      pasteboard.releaseGlobally()
      render()
      try? fm.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Directory editor: " + label) }
    }
    func wait(_ label: String, until condition: () -> Bool) throws {
      let deadline = Date().addingTimeInterval(8)
      while !condition() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
      }
      try check(condition(), label)
    }
    let folder = root.appendingPathComponent("资料 report.pdf")
    try fm.createDirectory(
      at: folder.appendingPathComponent("子目录/空白"), withIntermediateDirectories: true)
    try fm.createDirectory(
      at: folder.appendingPathComponent("空目录"), withIntermediateDirectories: true)
    let binary = Data([0, 255, 10, 20])
    try binary.write(to: folder.appendingPathComponent("data.bin"))
    try Data("中文 😀".utf8).write(to: folder.appendingPathComponent("子目录/文字.txt"))
    try Data("hidden".utf8).write(to: folder.appendingPathComponent(".hidden"))
    let sourceBefore = try AssetTree.read(folder, as: "attachments/original")
    let a = Session(try BundleStore.create(at: root.appendingPathComponent("source.kangaroo")))
    let b = Session(try BundleStore.create(at: root.appendingPathComponent("target.kangaroo")))
    sessions = [a, b]
    activeIndex = 0
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    let initialSelection = selection()
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    gates.append(release)
    assetImportCheckpoint = { phase in
      if phase.hasSuffix(":start") {
        entered.signal()
        guard release.wait(timeout: .now() + 8) == .success else {
          throw BundleFailure("Import test gate timed out")
        }
      }
    }
    try check(beginAssetImport([folder]), "start asynchronous folder import")
    var started = false
    try wait("worker entered while UI remains responsive") {
      if !started { started = entered.wait(timeout: .now()) == .success }
      return started
    }
    try check(
      window.attachedSheet === assetImportController?.window, "native progress sheet visible")
    try check(a.document == .emptyDocument && a.stagedAssets.isEmpty, "no partial insertion")
    assetImportController!.cancel()
    release.signal()
    try wait("cancel completes") { assetImportController == nil }
    try check(
      a.document == .emptyDocument && a.stagedDirectories.isEmpty && !a.undo.canUndo,
      "cancel leaves document and undo intact")
    try check(
      selection()?.path == initialSelection?.path && selection()?.range == initialSelection?.range,
      "cancel restores caret")
    assetImportCheckpoint = nil
    pasteboard.clearContents()
    pasteboard.writeObjects([folder as NSURL])
    try check(importPasteboardAssets(pasteboard), "Finder folder paste callback")
    try wait("folder paste completes") { assetImportController == nil }
    let document = a.document
    let tree = a.stagedTree
    try check(
      document.children.first?.type == "kangarooAttachment",
      "folder with PDF extension is an attachment")
    try check(
      tree.files.count == 3 && tree.directories.count == 4,
      "hidden files and empty nested folders captured")
    let href = document.children[0]["attrs"]["href"].string
    let relative = try DocumentAssets.relativePath(href)!
    try check(
      !fm.fileExists(atPath: a.store.url.appendingPathComponent(relative).path),
      "import remains staged before save")
    try check(
      mediaViews.count == 1 && mediaViews[0].detailLabel.stringValue.contains("文件夹"),
      "native folder card")
    a.undo.undo()
    try check(
      a.document == .emptyDocument && a.stagedTree == AssetTree(),
      "undo removes complete staged tree")
    a.undo.redo()
    try check(a.document == document && a.stagedTree == tree, "redo restores complete staged tree")
    let preview = try assetURL(href, session: a)
    try check(
      try AssetTree.read(preview, as: relative) == tree,
      "unsaved folder preview preserves complete tree")
    var actions: [LinkSystemAction] = []
    linkSystemActionHandler = {
      actions.append($0)
      return true
    }
    previewAsset(href, title: "文件夹", session: a)
    try check(actions == [.open(preview)], "folder opens through Finder instead of PDF preview")
    let context = LinkActionContext(
      session: a, document: a.document, bundle: a.store.url,
      link: NativeLinkContext(
        range: DocumentSelection(anchor: 0, head: 1), label: "资料 report.pdf", href: href,
        source: nil))
    try copyLinkFile(
      context, pasteboard: pasteboard, cacheDirectory: root.appendingPathComponent("clipboard"))
    let clipboardURL =
      (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      as! [URL])[0]
    try fm.removeItem(at: a.previewDirectory)
    try check(
      try AssetTree.read(clipboardURL, as: relative) == tree,
      "Finder clipboard folder survives preview cleanup")
    selectEntireDocument()
    try check(copyDocumentSelection(to: pasteboard), "copy complete unsaved folder")
    let payload = try JSONDecoder().decode(
      RichClipboard.self, from: pasteboard.data(forType: Self.richClipboardType)!)
    try check(
      payload.directories == tree.directories && payload.assets == tree.files,
      "rich clipboard carries directory snapshot")
    automaticSavingEnabled = true
    beginAutomaticSave(a)
    try wait("directory background save completes") { automaticSaveJobs.isEmpty }
    automaticSavingEnabled = false
    try check(
      !a.dirty && a.stagedTree == AssetTree(),
      "folder automatic save publishes tree and advances baseline")
    try check(
      try DocumentAssets.captureTree(a.document.children, root: a.store.url) == tree,
      "automatic save preserves directory snapshot")
    activeIndex = 1
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    try check(pasteDocument(from: pasteboard), "cross-document folder paste")
    let copied = b.document
    let copiedTree = b.stagedTree
    let copiedPath = try DocumentAssets.relativePath(copied.children[0]["attrs"]["href"].string)!
    try check(
      copiedPath == relative && copiedTree == tree.remapped(from: relative, to: copiedPath),
      "independent bundle preserves filename and exact snapshot")
    try check(
      copied.children[0]["attrs"]["id"] != document.children[0]["attrs"]["id"],
      "copied folder gets independent node identity")
    b.undo.undo()
    try check(b.document == .emptyDocument && b.stagedTree == AssetTree(), "paste undo")
    b.undo.redo()
    try check(b.document == copied && b.stagedTree == copiedTree, "paste redo")
    try check(saveSession(b), "save imported directory")
    try check(b.stagedTree == AssetTree(), "committed attachments no longer shadow live files")
    let savedURL = try assetURL(copied.children[0]["attrs"]["href"].string, session: b)
    try check(
      savedURL == b.store.url.appendingPathComponent(copiedPath),
      "open saved folder in actual bundle")
    // External file edits belong to the saved folder, not to the import-time snapshot.
    let modified = Data("external edit".utf8)
    try modified.write(to: savedURL.appendingPathComponent("data.bin"))
    selectEntireDocument()
    try check(copyDocumentSelection(to: pasteboard), "copy saved folder after external edit")
    let livePayload = try JSONDecoder().decode(
      RichClipboard.self, from: pasteboard.data(forType: Self.richClipboardType)!)
    try check(
      livePayload.assets?[copiedPath + "/data.bin"] == modified,
      "clipboard reads live committed folder")
    b.undo.undo()
    b.undo.redo()
    try check(
      b.stagedTree == AssetTree(), "undo snapshots cannot overwrite committed external changes")
    var edited = b.document
    edited["futureDirectory"] = .object(["keep": .bool(true)])
    change(edited, session: b, rerender: true)
    try check(saveSession(b), "further document save preserves live folder changes")
    try check(
      try Data(contentsOf: savedURL.appendingPathComponent("data.bin")) == modified,
      "external edit survives save")
    let output = ProcessInfo.processInfo.environment["KANGAROO_NATIVE_DIRECTORY_FIXTURE"].map {
      URL(fileURLWithPath: $0)
    }
    let destination = output ?? root.appendingPathComponent("directory-copy.kangaroo")
    try saveSessionAs(b, to: destination)
    let reopened = try BundleStore(url: destination)
    try check(
      reopened.warning == nil && reopened.originalDocument == b.document,
      "Save As and reopen directory document")
    try check(
      try Data(contentsOf: destination.appendingPathComponent(copiedPath + "/data.bin"))
        == modified, "Save As copies live folder bytes")
    try check(
      try AssetTree.read(folder, as: "attachments/original") == sourceBefore,
      "original folder remains untouched")
    // Importing a folder already inside this bundle reuses its path and files.
    let reused = try Self.readAssetImports(
      [destination.appendingPathComponent(copiedPath)], root: destination, staged: b.stagedTree)
    try check(
      reused.items[0].path == copiedPath && reused.assets == AssetTree(),
      "reuse existing bundled directory")
    for invalid in [
      destination, destination.appendingPathComponent("attachments"),
      destination.deletingLastPathComponent(),
    ] {
      var rejected = false
      do { _ = try Self.readAssetImports([invalid], root: destination, staged: AssetTree()) } catch
      { rejected = true }
      try check(rejected, "reject recursive self import")
    }
    window.contentView?.layoutSubtreeIfNeeded()
    let view = window.contentView!
    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "/private/tmp/kangaroo-native-directories.png"))
    print(
      "PASS native directories: cancellable background import, Finder paste, hidden/binary files, empty folders, folder preview, clipboard snapshot, cross-document copy, undo/redo, live saved attachments, Save As/reopen and source isolation"
    )
  }
}
