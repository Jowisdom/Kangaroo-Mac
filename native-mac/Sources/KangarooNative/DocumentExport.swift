import AppKit
import KangarooCore
import UniformTypeIdentifiers

enum NativeExportFormat: String { case html, pdf, markdown }

struct NativeExportSnapshot {
  var onProgress: ((Int) throws -> Void)?
  func checkpoint(_ page: Int = 0) throws { try onProgress?(page) }
  let document: JSONValue
  let root: URL
  let resourceRoot: URL
  let remotePreviews: [String: URL]
  let assets: [String: Data]
  let title: String
  let portable: PortableMarkdown
  init(_ session: Session) {
    document = session.document
    root = session.store.url
    resourceRoot = session.store.resourceRoot
    remotePreviews = session.remotePreviews
    let resources = session.stagedTree
    assets = resources.files
    title =
      session.isUntitled
      ? session.suggestedSaveTitle : session.store.url.deletingPathExtension().lastPathComponent
    portable = PortableMarkdown(source: session.store, document: document, title: title, staged: resources,
      blocked: session.attachmentLocations.blocked, english: NativeLanguage.current == "en")
  }
  func imageBytes(_ reference: String) throws -> Data? {
    try checkpoint()
    if let preview = remotePreviews[reference] { return try Data(contentsOf: preview) }
    if reference.hasPrefix("data:image/"), let comma = reference.firstIndex(of: ","),
      reference[..<comma].hasSuffix(";base64")
    {
      return Data(base64Encoded: String(reference[reference.index(after: comma)...]))
    }
    if root != resourceRoot, (try? DocumentAssets.relativePath(reference)) == nil {
      guard let file = AttachmentReferences.fileURL(reference, root: resourceRoot),
        WorkspaceFiles.contains(file.resolvingSymlinksInPath(), in: resourceRoot.resolvingSymlinksInPath()),
        (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
      return try Data(contentsOf: file)
    }
    guard let relative = try DocumentAssets.relativePath(reference) else { return nil }
    if let data = assets[relative] { return data }
    let url = try BundleStore.safeURL(relative, in: resourceRoot)
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
      return nil
    }
    return try Data(contentsOf: url)
  }
  func html() throws -> String {
    try DocumentExport.html(
      document, title: title,
      image: { reference in
        if remotePreviews[reference] == nil, let url = URL(string: reference),
          ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        {
          return reference
        }
        guard let data = try imageBytes(reference) else { return nil }
        let ext = remotePreviews[reference]?.pathExtension ?? URL(fileURLWithPath: reference.removingPercentEncoding ?? reference).pathExtension
        let mime =
          reference.hasPrefix("data:image/")
          ? String(reference.dropFirst(5).prefix(while: { $0 != ";" }))
          : UTType(filenameExtension: ext)?.preferredMIMEType ?? "image/png"
        return "data:\(mime);base64,\(data.base64EncodedString())"
      },
      math: { source, block in
        let rendered = MathRendering.render(
          source, size: 18, block: block, color: RichText.color("#2f261d"))
        guard rendered.error == nil else { return nil }
        guard let data = Self.mathPNG(rendered.image) else { return nil }
        return (
          "data:image/png;base64,\(data.base64EncodedString())", Double(rendered.image.size.width)
        )
      })
  }
  static func mathPNG(_ image: NSImage) -> Data? {
    let size = image.size
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * 2)),
        pixelsHigh: Int(ceil(size.height * 2)), bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
      )
    else { return nil }
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(origin: .zero, size: size))
    return bitmap.representation(using: .png, properties: [:])
  }
}

extension NativeApp {
  @objc func exportMarkdown() { if let session = current { exportDocument(session, format: .markdown) } }
  @objc func exportHTML() { if let session = current { exportDocument(session, format: .html) } }
  @objc func exportPDF() { if let session = current { exportDocument(session, format: .pdf) } }

  func exportDocument(_ session: Session, format: NativeExportFormat) {
    guard sessions.contains(where: { $0 === session }) else { return }
    func destination() throws -> URL? {
      // The window can reuse a single field editor for search and replace.
      // Remember its owning control before the file panel changes focus.
      let responder = window.firstResponder as? NSView
      let editor = responder as? NSTextView
      let field: NSTextField? = {
        guard let editor, editor.isFieldEditor else { return nil }
        if let control = editor.delegate as? NSTextField { return control }
        return [documentFind.query, documentFind.replacement, searchSidebar.input].first {
          $0.currentEditor() === editor
        }
      }()
      let range = editor?.selectedRange()
      let inDocument = current === session && field == nil && responder?.isDescendant(of: editorScroll) == true
      if inDocument { focused?.unmarkText() }
      let caret = inDocument ? selection() : nil
      let scroll = editorScroll.contentView.bounds.origin
      let originalTab = current
      defer {
        if current === originalTab {
          if let field, field.window === window, !field.isHiddenOrHasHiddenAncestor, field.isEnabled {
            if field.currentEditor() == nil { window.makeFirstResponder(field) }
            if let text = field.currentEditor() as? NSTextView, !text.hasMarkedText(),
              let range, NSMaxRange(range) <= text.string.utf16.count {
              text.setSelectedRange(range)
            }
          } else if inDocument {
            restoreSelection(caret)
          }
          editorScroll.contentView.scroll(to: scroll)
          editorScroll.reflectScrolledClipView(editorScroll.contentView)
        }
      }
      let target: URL?
      if let provider = exportDestinationProvider {
        target = try provider(session, format)
      } else if format == .markdown {
        let panel = NSOpenPanel()
        let english = NativeLanguage.current == "en"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.title = english ? "Export as Markdown" : "导出为 Markdown"
        panel.prompt = english ? "Export" : "导出"
        let name = NativeExportSnapshot(session).portable.name
        panel.message = english
          ? "Choose a location for a new “\(name) Markdown” folder. It will include the .md file and referenced local resources. Remote links stay online."
          : "请选择保存位置。将新建“\(name) Markdown”文件夹，包含 .md 文件及正文引用的本地资源。远程链接保留原地址。"
        if !session.isUntitled { panel.directoryURL = session.store.url.deletingLastPathComponent() }
        target = panel.runModal() == .OK ? panel.url : nil
      } else {
        let panel = NSSavePanel()
        panel.title = NativeLanguage.text(format == .html ? "导出为 HTML 单文件" : "导出为 PDF")
        panel.allowedContentTypes = [format == .html ? .html : .pdf]
        panel.nameFieldStringValue = NativeExportSnapshot(session).title + "." + format.rawValue
        if !session.isUntitled {
          panel.directoryURL = session.store.url.deletingLastPathComponent()
        }
        target = panel.runModal() == .OK ? panel.url : nil
      }
      return target
    }
    do {
      // Restore the parent window before presenting the progress sheet.
      guard let target = try destination() else { return }
      let snapshot = NativeExportSnapshot(session)
      if exportDestinationProvider != nil {
        try writeExport(snapshot, format: format, to: target)
      } else {
        beginExport(snapshot, format: format, to: target)
      }
    } catch { show(error) }
  }

  func beginExport(_ snapshot: NativeExportSnapshot, format: NativeExportFormat, to target: URL) {
    let controller = AssetImportController()
    let english = NativeLanguage.current == "en"
    guard let panel = controller.window else { return }
    panel.title = (english ? "Exporting " : "正在导出 ") + (format == .markdown ? "Markdown" : format.rawValue.uppercased())
    controller.detail.stringValue = target.lastPathComponent
    window.beginSheet(panel)
    DispatchQueue.global(qos: .userInitiated).async {
      var job = snapshot
      job.onProgress = { page in
        try controller.checkCancellation()
        if page > 0 {
          DispatchQueue.main.async {
            controller.detail.stringValue = (english ? "Page \(page)" : "第 \(page) 页") + " · " + target.lastPathComponent
          }
        }
      }
      let result = Result { try self.writeExport(job, format: format, to: target) }
      DispatchQueue.main.async {
        self.window.endSheet(panel)
        if format == .markdown && !NativeRuntime.checking, case .success(let file) = result {
          NSWorkspace.shared.activateFileViewerSelecting([file])
        }
        if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled {
          self.show(error)
        }
      }
    }
  }

  @discardableResult
  func writeExport(_ snapshot: NativeExportSnapshot, format: NativeExportFormat, to target: URL)
    throws -> URL
  {
    try requireOutsideDrafts(target)
    if format == .markdown {
      return try snapshot.portable.write(in: target, checkpoint: { try snapshot.checkpoint() })
    }
    let resolved = target.standardizedFileURL.resolvingSymlinksInPath().path
    let bundle = snapshot.root.standardizedFileURL.resolvingSymlinksInPath().path
    var ancestor = target.deletingLastPathComponent().resolvingSymlinksInPath()
    while ancestor.path != "/" {
      guard ancestor.pathExtension.lowercased() != "kangaroo" else {
        throw BundleFailure("请选择文档包外的导出位置。")
      }
      ancestor.deleteLastPathComponent()
    }
    guard target.isFileURL, target.pathExtension.lowercased() == format.rawValue,
      resolved != bundle, !resolved.hasPrefix(bundle + "/")
    else {
      throw BundleFailure("请选择文档包外的 \(format.rawValue.uppercased()) 文件位置。")
    }
    try snapshot.checkpoint()
    let data = try format == .html ? Data(snapshot.html().utf8) : NativePDFExport.data(snapshot)
    try snapshot.checkpoint()
    try data.write(to: target, options: .atomic)
    return target
  }
}
