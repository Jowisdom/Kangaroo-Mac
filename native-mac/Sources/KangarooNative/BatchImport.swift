import AppKit
import KangarooCore

enum BatchImport {
  case markdown(URL)
  case textBundles([URL])

  private static func textBundle(_ url: URL) -> Bool {
    guard url.pathExtension.lowercased() != "kangaroo" else { return false }
    if url.pathExtension.lowercased() == "textbundle" { return true }
    guard let info = try? BundleStore.safeURL("info.json", in: url),
      let bytes = try? Data(contentsOf: info),
      let type = (try? JSONDecoder().decode(JSONValue.self, from: bytes))?["type"].string
    else { return false }
    return type.range(of: #"(?:^|[./])markdown$"#, options: [.regularExpression, .caseInsensitive]) != nil
  }

  func run(to destination: URL, workspace: URL?, check: @escaping () throws -> Void,
    progress: (Int, Int, String) -> Void) throws -> [URL] {
    let fm = FileManager.default
    let root = destination.standardizedFileURL.resolvingSymlinksInPath()
    func validate(_ folder: URL) throws {
      if let workspace = workspace?.resolvingSymlinksInPath() {
        for name in [WorkspaceFiles.diary, WorkspaceFiles.trash]
        where WorkspaceFiles.contains(folder, in: workspace.appendingPathComponent(name)) {
          throw BundleFailure("不能将文档导入 \(name) 文件夹。")
        }
      }
      var parent = folder
      while parent.path != "/" {
        if ["kangaroo", "textbundle"].contains(parent.pathExtension.lowercased()) || Self.textBundle(parent) {
          throw BundleFailure("导入目标不能在文档包内。")
        }
        parent.deleteLastPathComponent()
      }
    }
    try validate(root)
    var sources = [URL]()
    var folderRoot: URL?
    switch self {
    case .markdown(let input):
      let source = input.standardizedFileURL.resolvingSymlinksInPath()
      guard source.pathExtension.lowercased() != "kangaroo", !Self.textBundle(source) else {
        throw BundleFailure("请选择一个包含 Markdown 文件的普通文件夹。")
      }
      folderRoot = source
      func scan(_ directory: URL) throws {
        let entries = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys:
          [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
        for child in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
          try check()
          // Keep one spelling of /var and /private/var for relative paths and cross-links.
          let url = directory.appendingPathComponent(child.lastPathComponent)
          let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
          if values.isSymbolicLink == true { continue }
          if values.isDirectory == true {
            if url.pathExtension.lowercased() == "kangaroo" || Self.textBundle(url) { continue }
            try scan(url)
          } else if values.isRegularFile == true && LegacyImport.markdownExtensions.contains(url.pathExtension.lowercased()) {
            sources.append(url)
          }
        }
      }
      try scan(source)
      guard !sources.isEmpty else { throw BundleFailure("所选文件夹中没有找到 Markdown 文件（.md、.markdown、.mdown 或 .mkd）。") }
    case .textBundles(let urls):
      var seen = Set<String>()
      for input in urls {
        try check()
        let url = input.standardizedFileURL
        guard seen.insert(url.path).inserted else { continue }
        guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
          Self.textBundle(url), ["text.md", "text.markdown"].contains(where: {
            guard let file = try? BundleStore.safeURL($0, in: url) else { return false }
            return (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
          }), !WorkspaceFiles.contains(root, in: url.resolvingSymlinksInPath())
        else { throw BundleFailure("无效的 TextBundle 或导入目标：\(url.lastPathComponent)") }
        sources.append(url)
      }
    }
    guard !sources.isEmpty else { return [] }
    let stage = root.appendingPathComponent(".kangaroo-batch-" + UUID().uuidString)
    try fm.createDirectory(at: stage, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: stage) }
    var reserved = Set<String>(), map = [String: URL]()
    var jobs = [(source: URL, temporary: URL, output: URL)]()
    for source in sources {
      try check()
      let subdir = folderRoot.flatMap { WorkspaceFiles.relative(source.deletingLastPathComponent(), to: $0) } ?? ""
      let parent = subdir.isEmpty ? root : try BundleStore.safeURL(subdir, in: root)
      try validate(parent)
      let temporary = stage.appendingPathComponent(subdir)
      try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
      var stem = source.deletingPathExtension().lastPathComponent
      if case .textBundles = self, source.pathExtension.lowercased() != "textbundle" {
        stem = source.lastPathComponent
      }
      var count = 1
      while true {
        let name = stem + (count == 1 ? "" : " \(count)") + ".kangaroo"
        guard name.utf8.count <= 255 else { throw BundleFailure("导入文件名过长：\(name)") }
        let output = parent.appendingPathComponent(name)
        if !fm.fileExists(atPath: output.path) && reserved.insert(output.path.lowercased()).inserted {
          let staged = temporary.appendingPathComponent(name)
          jobs.append((source, staged, output))
          map[source.path] = staged
          break
        }
        count += 1
      }
    }
    // Validate and copy every document before publishing the first one.
    for (index, job) in jobs.enumerated() {
      try check()
      progress(index + 1, jobs.count, job.source.lastPathComponent)
      _ = try LegacyImport.importDocument(from: job.source, to: job.temporary, folderRoot: folderRoot,
        linkedBundles: map, checkpoint: { _ in try check() })
    }
    try check()
    for job in jobs {
      if fm.fileExists(atPath: job.output.path) { throw BundleFailure("导入期间目标已被占用：\(job.output.path)") }
    }
    // Publishing is deliberately non-cancellable. Never overwrite a racing writer.
    for (index, job) in jobs.enumerated() {
      do {
        let parent = job.output.deletingLastPathComponent()
        if let relative = WorkspaceFiles.relative(parent, to: root) {
          _ = try BundleStore.safeURL(relative, in: root)
          try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        guard renamex_np(job.temporary.path, job.output.path, UInt32(RENAME_EXCL)) == 0 else {
          throw BundleFailure(String(cString: strerror(errno)))
        }
      } catch {
        throw BundleFailure("已导入 \(index) 个文档，无法写入 \(job.output.path)：\(error.localizedDescription)")
      }
    }
    return jobs.map(\.output)
  }
}

extension NativeApp {
  private func importFolder(_ title: String, initial: URL? = nil) -> URL? {
    let panel = NSOpenPanel()
    panel.title = NativeLanguage.text(title)
    panel.directoryURL = initial
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = initial != nil
    return panel.runModal() == .OK ? panel.url : nil
  }

  @objc func importMarkdownFolder() {
    if rendererClosed { revealAppWindow().importMarkdownFolder(); return }
    guard let source = importFolder("选择 Markdown 文件夹"),
      let destination = importFolder("选择导入位置", initial: workspace ?? source) else { return }
    startBatchImport(.markdown(source), destination: destination)
  }

  @objc func importTextBundles() {
    if rendererClosed { revealAppWindow().importTextBundles(); return }
    let panel = NSOpenPanel()
    panel.title = NativeLanguage.text("导入 TextBundle")
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = true
    panel.treatsFilePackagesAsDirectories = true
    guard panel.runModal() == .OK, let first = panel.urls.first,
      let destination = workspace ?? importFolder("选择导入位置", initial: first.deletingLastPathComponent()) else { return }
    startBatchImport(.textBundles(panel.urls), destination: destination)
  }

  private func startBatchImport(_ batch: BatchImport, destination: URL) {
    guard assetImportController == nil, window.attachedSheet == nil else { return }
    do { try requireOutsideDrafts(destination) } catch { show(error); return }
    let controller = AssetImportController(), originalWorkspace = workspace
    controller.window?.title = NativeLanguage.text("导入文档")
    controller.detail.stringValue = NativeLanguage.text("正在检查导入文件…")
    assetImportController = controller
    window.beginSheet(controller.window!)
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = Result {
        try batch.run(to: destination, workspace: originalWorkspace, check: controller.checkCancellation) { index, total, name in
          DispatchQueue.main.async {
            guard (try? controller.checkCancellation()) != nil else { return }
            controller.detail.stringValue = (NativeLanguage.current == "en" ? "Importing " : "正在导入 ") + "\(index) / \(total)　\(name)"
          }
        }
      }
      DispatchQueue.main.async {
        guard let self, self.assetImportController === controller else { return }
        self.window.endSheet(controller.window!)
        controller.window?.orderOut(nil)
        self.assetImportController = nil
        guard !self.rendererClosed else { return }
        do {
          let urls = try result.get()
          if case .textBundles = batch { self.rememberImports(urls) }
          if let root = self.workspace, WorkspaceFiles.contains(destination, in: root) {
            for url in urls { self.recordWorkspaceArrival(url) }
            self.reloadWorkspaceTree()
            self.showWorkspacePane()
          }
          if case .markdown = batch, urls.count == 1 { self.open(urls[0]) }
          let alert = NSAlert()
          alert.messageText = NativeLanguage.text("导入完成")
          alert.informativeText = NativeLanguage.current == "en"
            ? "Imported \(urls.count) document(s) into \(destination.path)"
            : "已将 \(urls.count) 个文档导入 \(destination.path)"
          alert.beginSheetModal(for: self.window)
        } catch let error as CocoaError where error.code == .userCancelled {
        } catch { self.reloadWorkspaceTree(); self.show(error) }
      }
    }
  }
}
