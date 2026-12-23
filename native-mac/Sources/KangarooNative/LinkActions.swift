import AppKit
import KangarooCore
import UniformTypeIdentifiers

final class LinkMenuItem: NSMenuItem {
  let invoke: () -> Void
  init(_ title: String, enabled: Bool = true, action: @escaping () -> Void) {
    invoke = action
    super.init(title: NativeLanguage.text(title), action: #selector(invokeAction), keyEquivalent: "")
    target = self
    isEnabled = enabled
    let symbols = [
      "打开": "link", "编辑链接": "pencil", "复制附件": "doc.on.doc", "选择应用打开": "arrow.up.forward.app",
      "打开所在目录": "folder", "删除": "trash",
    ]
    if let symbol = symbols[title] {
      image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
    if title == "删除", enabled {
      attributedTitle = NSAttributedString(
        string: NativeLanguage.text(title), attributes: [.foregroundColor: NSColor.systemRed])
    }
  }
  required init(coder: NSCoder) { fatalError() }
  @objc func invokeAction() { if isEnabled { invoke() } }
}

enum LinkSystemAction: Equatable {
  case open(URL)
  case reveal(URL)
  case openWith(URL, application: URL)
}

struct LinkActionContext {
  let session: Session
  let document: JSONValue
  let bundle: URL
  let link: NativeLinkContext
  var nodePath: [Int]? = nil
}

extension NativeApp {
  func linkActionContext(_ text: BlockTextView, offset: Int) -> LinkActionContext? {
    guard let session = current, offset >= 0, offset < text.attributedString().length,
      text.attributedString().attribute(.link, at: offset, effectiveRange: nil) != nil
    else { return nil }
    focused?.unmarkText()
    restoreSelection(
      EditorSelection(path: text.nodePath, range: NSRange(location: offset, length: 0)))
    guard let link = linkContext(), !link.href.isEmpty else { return nil }
    if let start = try? DocumentModel.position(in: session.document, path: text.nodePath, offset: 0)
    {
      let range = NSRange(
        location: link.range.from - start, length: link.range.to - link.range.from)
      restoreSelection(EditorSelection(path: text.nodePath, range: range))
      text.linkSelectionRange = range
    }
    return LinkActionContext(
      session: session, document: session.document, bundle: session.store.url, link: link)
  }
  func linkOffset(_ text: BlockTextView, event: NSEvent) -> Int? {
    guard let layout = text.layoutManager, let container = text.textContainer else { return nil }
    let point = text.convert(event.locationInWindow, from: nil)
    let local = NSPoint(
      x: point.x - text.textContainerOrigin.x, y: point.y - text.textContainerOrigin.y)
    var fraction: CGFloat = 0
    let glyph = layout.glyphIndex(
      for: local, in: container, fractionOfDistanceThroughGlyph: &fraction)
    guard glyph < layout.numberOfGlyphs,
      layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        .contains(local)
    else { return nil }
    return layout.characterIndexForGlyph(at: glyph)
  }
  func handleLinkDoubleClick(_ text: BlockTextView, event: NSEvent) -> Bool {
    guard event.clickCount == 2, let offset = linkOffset(text, event: event),
      let context = linkActionContext(text, offset: offset)
    else { return false }
    do { try openLink(context) } catch { show(error) }
    return true
  }
  func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
    // NSTextView's default handler cannot resolve bundle-relative or staged files.
    guard let text = textView as? BlockTextView,
      let context = linkActionContext(text, offset: charIndex)
    else { return true }
    do { try openLink(context) } catch { show(error) }
    return true
  }
  func resolvedLink(_ context: LinkActionContext) throws -> LinkTarget? {
    guard context.session.store.url == context.bundle else {
      throw BundleFailure("文档位置已改变，请重新选择链接。")
    }
    // Bundle attachment URLs encode literal # and % in filenames. Resolve both
    // staged and committed files through the same path decoder.
    if (try? DocumentAssets.relativePath(context.link.href)) != nil {
      return .file(try assetURL(context.link.href, session: context.session))
    }
    // Query and anchor suffixes on imported cross-document links are not
    // part of the filename. A percent-escaped # remains part of the name.
    if let separator = context.link.href.firstIndex(where: { $0 == "#" || $0 == "?" }) {
      let path = String(context.link.href[..<separator])
      if path.lowercased().hasSuffix(".kangaroo"), let url = editableFileURL(path, root: context.session.store.resourceRoot),
        WorkspaceFiles.isBundle(url) { return .file(url) }
    }
    if let url = editableFileURL(context.link.href, root: context.session.store.resourceRoot) { return .file(url) }
    return try LinkTarget.resolve(context.link.href, document: context.bundle)
  }

  func existingLinkFile(_ context: LinkActionContext) throws -> URL {
    guard case .file(let url) = try resolvedLink(context),
      FileManager.default.fileExists(atPath: url.path)
    else {
      throw BundleFailure("链接指向的文件已移动或不存在。")
    }
    return url
  }
  func dispatchLinkSystemAction(_ action: LinkSystemAction) throws {
    if let handler = linkSystemActionHandler {
      guard handler(action) else { throw BundleFailure("系统未能打开链接。") }
      return
    }
    switch action {
    case .open(let url):
      guard NSWorkspace.shared.open(url) else {
        throw BundleFailure("系统未能打开链接：\(url.absoluteString)")
      }
    case .reveal(let url): NSWorkspace.shared.activateFileViewerSelecting([url])
    case .openWith(let url, let application):
      NSWorkspace.shared.open(
        [url], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration()
      ) { [weak self] _, error in
        if let error { DispatchQueue.main.async { self?.show(error) } }
      }
    }
  }
  func openLink(_ context: LinkActionContext) throws {
    guard let target = try resolvedLink(context) else { return }
    if target.isFile {
      let url = try existingLinkFile(context)
      if url.pathExtension.lowercased() == "kangaroo", WorkspaceFiles.isBundle(url),
        !WorkspaceFiles.contains(url, in: context.bundle.appendingPathComponent("attachments")) {
        open(url)
        return
      }
    }
    try dispatchLinkSystemAction(.open(target.url))
  }
  func revealLink(_ context: LinkActionContext) throws {
    try dispatchLinkSystemAction(.reveal(existingLinkFile(context)))
  }
  func copyLinkFile(
    _ context: LinkActionContext, pasteboard: NSPasteboard = .editorClipboard, cacheDirectory: URL? = nil
  ) throws {
    let url = try existingLinkFile(context)
    try writeFileClipboard(url, stagedPath: try? DocumentAssets.relativePath(context.link.href),
      session: context.session, pasteboard: pasteboard, cacheDirectory: cacheDirectory)
  }
  func writeFileClipboard(_ source: URL, stagedPath: String?, session: Session,
    pasteboard: NSPasteboard, cacheDirectory: URL? = nil, captured: AssetTree? = nil) throws {
    var url = source
    let staged = session.stagedTree
    let fm = FileManager.default
    var unpublished: URL?
    defer { if let unpublished { try? fm.removeItem(at: unpublished) } }
    if let relative = stagedPath,
      session.isUntitled || staged.files[relative] != nil || staged.directories.contains(relative)
    {
      // First save and discard remove the draft's on-disk files as well as
      // previews. Reuse the rich clipboard snapshot when it already exists.
      let assets: AssetTree
      if let captured { assets = captured }
      else if staged.files[relative] != nil || staged.directories.contains(relative) { assets = staged }
      else { assets = try AssetTree.read(source, as: relative) }
      let cache =
        cacheDirectory
        ?? fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Kangaroo Native/file-clipboard")
      let snapshot = cache.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try fm.createDirectory(at: cache, withIntermediateDirectories: true)
      try fm.createDirectory(at: snapshot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      unpublished = snapshot
      let path = "attachments/" + url.lastPathComponent
      try assets.remapped(from: relative, to: path).write(into: snapshot)
      url = snapshot.appendingPathComponent(path)
    }
    pasteboard.clearContents()
    guard pasteboard.writeObjects([url as NSURL]) else { throw BundleFailure("未能复制附件到剪贴板。") }
    unpublished = nil
  }
  func chooseApplicationForLink(_ context: LinkActionContext) {
    do {
      _ = try existingLinkFile(context)
      let panel = NSOpenPanel()
      panel.title = NativeLanguage.text("选择打开目标的应用")
      panel.allowedContentTypes = [.applicationBundle]
      panel.directoryURL = URL(fileURLWithPath: "/Applications")
      panel.canChooseFiles = true
      panel.canChooseDirectories = false
      panel.allowsMultipleSelection = false
      panel.beginSheetModal(for: window) { [weak self] response in
        guard response == .OK, let application = panel.url else { return }
        do { try self?.openLink(context, with: application) } catch { self?.show(error) }
      }
    } catch { show(error) }
  }
  func openLink(_ context: LinkActionContext, with application: URL) throws {
    guard application.pathExtension.lowercased() == "app",
      FileManager.default.fileExists(atPath: application.path)
    else {
      throw BundleFailure("请选择有效的 macOS 应用程序。")
    }
    try dispatchLinkSystemAction(.openWith(existingLinkFile(context), application: application))
  }
  func validateLinkMutation(_ context: LinkActionContext) throws {
    guard current === context.session, context.session.store.url == context.bundle,
      context.session.document == context.document
    else { throw BundleFailure("文档已改变，请重新选择链接。") }
    guard context.session.store.warning == nil else { throw BundleFailure("此文档当前只读。") }
  }
  func deleteLink(_ context: LinkActionContext) throws {
    try validateLinkMutation(context)
    let before = selection()
    let edit = try DocumentModel.replaceFitted(
      context.document, from: context.link.range.from, to: context.link.range.to,
      with: DocumentSlice(content: []))
    change(edit.document, session: context.session, rerender: true, afterPosition: edit.caret, undoSelection: before)
  }
  func linkMenu(_ context: LinkActionContext) -> NSMenu {
    let menu = NSMenu(title: NativeLanguage.text("链接"))
    menu.autoenablesItems = false
    menu.minimumWidth = 152
    let target = try? resolvedLink(context)
    let file = try? existingLinkFile(context)
    let writable = context.session.store.warning == nil
    func add(_ title: String, enabled: Bool = true, _ action: @escaping () throws -> Void) {
      menu.addItem(
        LinkMenuItem(title, enabled: enabled) { [weak self] in
          do { try action() } catch { self?.show(error) }
        })
    }
    add("打开", enabled: target != nil) { [weak self] in try self?.openLink(context) }
    add("编辑链接", enabled: writable) { [weak self] in
      guard let self else { return }
      try validateLinkMutation(context)
      showContextLinkEditor(context)
    }
    if target?.isFile == true {
      add("复制附件", enabled: file != nil) { [weak self] in try self?.copyLinkFile(context) }
      if file != nil {
        add("选择应用打开") { [weak self] in self?.chooseApplicationForLink(context) }
        menu.addItem(.separator())
        add("打开所在目录") { [weak self] in try self?.revealLink(context) }
      }
    }
    menu.addItem(.separator())
    add("删除", enabled: writable) { [weak self] in try self?.deleteLink(context) }
    return menu
  }
  func linkContextMenu(_ text: BlockTextView, event: NSEvent) -> NSMenu? {
    guard let offset = linkOffset(text, event: event),
      let context = linkActionContext(text, offset: offset)
    else { return nil }
    return linkMenu(context)
  }
}
