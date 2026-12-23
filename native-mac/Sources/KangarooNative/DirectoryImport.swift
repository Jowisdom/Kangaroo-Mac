import AppKit
import KangarooCore

struct ImportedAsset {
  let name: String
  let path: String
  let directory: Bool
  var image = false
}

final class AssetImportController: NSWindowController {
  private let lock = NSLock()
  private var cancelled = false
  let detail = NSTextField(labelWithString: NativeLanguage.text("正在读取文件与文件夹…"))
  private let cancelButton = NSButton(title: NativeLanguage.text("取消"), target: nil, action: nil)
  init() {
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 150), styleMask: [.titled],
      backing: .buffered, defer: false)
    super.init(window: panel)
    panel.title = NativeLanguage.text("正在导入附件")
    let root = NSStackView()
    root.orientation = .vertical
    root.alignment = .leading
    root.spacing = 16
    root.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
    root.translatesAutoresizingMaskIntoConstraints = false
    panel.contentView!.addSubview(root)
    NSLayoutConstraint.activate([
      root.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor),
      root.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor),
      root.topAnchor.constraint(equalTo: panel.contentView!.topAnchor),
      root.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor),
    ])
    detail.lineBreakMode = .byTruncatingMiddle
    root.addArrangedSubview(detail)
    let progress = NSProgressIndicator()
    progress.style = .bar
    progress.isIndeterminate = true
    progress.startAnimation(nil)
    root.addArrangedSubview(progress)
    cancelButton.target = self
    cancelButton.action = #selector(cancel)
    cancelButton.keyEquivalent = "\u{1b}"
    cancelButton.bezelStyle = .rounded
    root.addArrangedSubview(cancelButton)
    detail.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40).isActive = true
    progress.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc func cancel() {
    lock.lock()
    cancelled = true
    lock.unlock()
    detail.stringValue = NativeLanguage.text("正在取消…")
    cancelButton.isEnabled = false
  }
  func checkCancellation() throws {
    lock.lock()
    let value = cancelled
    lock.unlock()
    if value { throw CocoaError(.userCancelled) }
  }
}

extension NativeApp {
  static func readAssetImports(
    _ urls: [URL], root: URL, staged: AssetTree,
    unreferenced: Bool = false,
    checkpoint: ((String) throws -> Void)? = nil
  ) throws -> (items: [ImportedAsset], assets: AssetTree) {
    var assets = staged
    var items: [ImportedAsset] = []
    let rootPath = root.resolvingSymlinksInPath().path
    for url in urls {
      guard url.isFileURL else { throw BundleFailure("请选择本地文件或文件夹。") }
      let kind =
        try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
      guard kind == .typeRegular || kind == .typeDirectory else {
        throw BundleFailure("附件不能是符号链接或特殊文件。")
      }
      let directory = kind == .typeDirectory
      let sourcePath = url.resolvingSymlinksInPath().path
      if directory
        && (sourcePath == rootPath || rootPath.hasPrefix(sourcePath + "/")
          || sourcePath == rootPath + "/attachments")
      {
        throw BundleFailure("不能将文档、附件根目录或其上级文件夹复制到自身内部。")
      }
      let image = !unreferenced && !directory && AttachmentNames.isImageFilename(url.lastPathComponent)
      let destination: String
      if sourcePath.hasPrefix(rootPath + "/attachments/")
        || image && sourcePath.hasPrefix(rootPath + "/assets/")
      {
        destination = String(sourcePath.dropFirst(rootPath.count + 1))
        _ = try BundleStore.safeURL(destination, in: root)
      } else {
        destination =
          try image
          ? AttachmentNames.image(root: root, staged: assets.files, directories: assets.directories)
          : DocumentAssets.uniquePath(
            filename: url.lastPathComponent, root: root, staged: assets.files,
            directories: assets.directories)
        let tree = try AssetTree.read(url, as: destination) { phase in
          try checkpoint?(url.lastPathComponent + ":" + phase)
        }
        try assets.merge(tree)
      }
      items.append(
        ImportedAsset(
          name: URL(fileURLWithPath: destination).lastPathComponent, path: destination,
          directory: directory, image: image))
    }
    return (items, assets)
  }

  @discardableResult func beginAssetImport(_ urls: [URL], at position: Int? = nil, unreferenced: Bool = false) -> Bool {
    beginDroppedFiles(urls.map(DroppedFile.local), at: position, unreferenced: unreferenced)
  }

  @discardableResult func beginDroppedFiles(_ files: [DroppedFile], at position: Int? = nil,
    unreferenced: Bool = false, isDrop: Bool = false, onFailure: ((Error) -> Void)? = nil) -> Bool {
    guard !files.isEmpty, assetImportController == nil, window.attachedSheet == nil,
      let session = current, session.store.warning == nil else { return false }
    focused?.unmarkText()
    let document = session.document
    let selection = selection()
    let root = session.store.url
    let resourceRoot = session.store.resourceRoot
    if unreferenced && session.store.isMarkdownFile { return false }
    let staged = session.stagedTree
    let delivery: PromisedFileDrop
    do { delivery = try PromisedFileDrop(files) }
    catch { show(error); return false }
    let controller = AssetImportController()
    let checkpoint = assetImportCheckpoint
    assetImportController = controller
    window.beginSheet(controller.window!)
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      var lastUpdate = Date.timeIntervalSinceReferenceDate
      let result = Result {
        defer { withExtendedLifetime(delivery) {} }
        let urls = try delivery.wait(check: controller.checkCancellation)
        let imported = try Self.readAssetImports(urls, root: resourceRoot, staged: staged, unreferenced: unreferenced) { phase in
          try controller.checkCancellation()
          try checkpoint?(phase)
          let now = Date.timeIntervalSinceReferenceDate
          if now - lastUpdate > 0.1 {
            lastUpdate = now
            DispatchQueue.main.async { [weak controller = controller] in
              guard let controller, (try? controller.checkCancellation()) != nil else { return }
              controller.detail.stringValue = (NativeLanguage.current == "en" ? "Reading " : "正在读取：") + phase.components(separatedBy: ":").first!
            }
          }
        }
        try controller.checkCancellation()
        return imported
      }
      DispatchQueue.main.async {
        guard let self, self.assetImportController === controller else { return }
        self.window.endSheet(controller.window!)
        controller.window?.orderOut(nil)
        self.assetImportController = nil
        do {
          try controller.checkCancellation()
          let imported = try result.get()
          guard self.current === session, session.document == document, session.store.url == root,
            self.sessions.contains(where: { $0 === session })
          else {
            throw BundleFailure(NativeLanguage.text("导入期间文档已改变，本次附件尚未插入，请重新导入。"))
          }
          if !isDrop || unreferenced { self.restoreSelection(selection, reveal: !isDrop) }
          if unreferenced {
            self.performAfterAutomaticSaves {
              guard self.current === session, session.store.url == root else { return }
              let paths = imported.items.map(\.path).filter { staged.files[$0] == nil && !staged.directories.contains($0) }
              do { try self.publishUnreferencedAttachments(paths, tree: imported.assets, session: session) }
              catch { self.show(error) }
            }
          } else {
            try self.insertImportedAssets(imported.items, assets: imported.assets, session: session, at: position,
              isDrop: isDrop)
          }
        } catch let error as CocoaError where error.code == .userCancelled {
          if self.current === session, session.document == document {
            self.restoreSelection(selection, reveal: !isDrop)
          }
        } catch { (onFailure ?? self.show)(error) }
      }
    }
    return true
  }
}
