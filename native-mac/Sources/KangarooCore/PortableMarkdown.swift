import CryptoKit
import Darwin
import Foundation

/// UTF-8 Markdown and only the referenced resources, in one independently
/// movable folder. The writer has no save, recovery, or import side effects.
public struct PortableMarkdown {
  let source: BundleStore
  let document: JSONValue
  let staged: AssetTree
  let blocked: Set<String>
  let english: Bool
  public let name: String

  public init(source: BundleStore, document: JSONValue, title: String, staged: AssetTree,
    blocked: Set<String> = [], english: Bool = false) {
    self.source = source.detachedSaveCopy()
    self.document = document
    self.staged = staged
    self.blocked = blocked
    self.english = english
    let cleaned = title.replacingOccurrences(of: #"[<>:"/\\|?*\x00-\x1F]"#, with: "_",
      options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    var stem = ""
    for character in cleaned {
      guard stem.utf8.count + String(character).utf8.count <= 220 else { break }
      stem.append(character)
    }
    name = stem.isEmpty ? (english ? "Untitled" : "未命名") : stem
  }

  private func failure(_ zh: String, _ en: String, _ item: String = "") -> BundleFailure {
    BundleFailure((english ? en : zh) + (item.isEmpty ? "" : "\n" + item))
  }

  private func unsafe(_ path: String) -> BundleFailure {
    failure("只能导出文档内的普通相对资源。请检查链接、隐藏文件或符号链接。",
      "Only local resources inside the document can be exported. Check links, hidden files and symbolic links.", path)
  }

  private func changed(_ path: String) -> BundleFailure {
    failure("导出期间文件已变化，请检查后重试。", "A file changed during export. Check it and try again.", path)
  }

  // Preserve subdirectories, so two files called photo.png never alias.
  // Standalone notes can also refer to ordinary files beside the Markdown.
  private func outputPath(_ path: String) -> String {
    if path.hasPrefix("attachments/") || path.hasPrefix("assets/") { return path }
    return "resources/" + path
  }

  private func validatePath(_ path: String) throws {
    let parts = path.components(separatedBy: "/")
    guard !path.hasPrefix("~"), !path.contains("\\"), !path.contains("\0"),
      parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".")
        && !["kangaroo", "textbundle"].contains(($0 as NSString).pathExtension.lowercased()) }),
      source.isMarkdownFile || path.hasPrefix("attachments/") || path.hasPrefix("assets/"),
      !blocked.contains(path)
    else { throw unsafe(path) }
  }

  /// Rewrite actual link marks and media nodes, leaving code and literal
  /// Markdown examples alone. Never substitute an absolute local path.
  private func project(_ references: inout Set<String>) throws -> Data {
    func destination(_ input: String) throws -> String {
      let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
      if value.hasPrefix("#") || value.hasPrefix("?") || value.hasPrefix("//") { return value }
      if let scheme = URL(string: value)?.scheme?.lowercased() {
        guard ["http", "https", "mailto", "tel"].contains(scheme) || value.lowercased().hasPrefix("data:image/")
        else { throw unsafe(value) }
        return value
      }
      let delimiter = value.firstIndex { $0 == "?" || $0 == "#" } ?? value.endIndex
      let suffix = String(value[delimiter...])
      let encoded = String(value[..<delimiter])
      var path = encoded.removingPercentEncoding ?? encoded
      while path.hasPrefix("./") { path.removeFirst(2) }
      if path.hasSuffix("/") { path.removeLast() }
      try validatePath(path)
      if source.isMarkdownFile && path == source.url.lastPathComponent {
        return DocumentAssets.encodedPath(name + ".md") + suffix
      }
      references.insert(path)
      return DocumentAssets.encodedPath(outputPath(path)) + suffix
    }
    func cleanTitle(_ value: JSONValue) -> JSONValue {
      guard !value.string.isEmpty else { return value }
      let text = AttachmentReferences.titleForFile(value.string, identity: nil, width: nil)
      return text.isEmpty ? .null : .string(text)
    }
    func visit(_ node: JSONValue) throws -> JSONValue {
      if node.type == "codeBlock" { return node }
      var result = node
      if ["image", "kangarooAttachment", "kangarooPdf", "kangarooVideo"].contains(node.type) {
        let key = node.type == "image" ? "src" : "href"
        result["attrs"][key] = .string(try destination(node["attrs"][key].string))
        result["attrs"]["title"] = cleanTitle(node["attrs"]["title"])
        result["attrs"]["identity"] = .null
        if node.type == "kangarooPdf" { result["type"] = .string("kangarooAttachment") }
      }
      if case .array(let marks) = node["marks"] {
        result["marks"] = .array(try marks.map { mark in
          guard mark.type == "link" else { return mark }
          var next = mark
          next["attrs"]["href"] = .string(try destination(mark["attrs"]["href"].string))
          next["attrs"]["title"] = cleanTitle(mark["attrs"]["title"])
          return next
        })
      }
      if case .array(let children) = node["content"] {
        result["content"] = .array(EditableLinks.retargetSources(original: children, mapped: try children.map(visit)))
      }
      return result
    }
    return Data(try Markdown.render(visit(document)).utf8)
  }

  /// Record identity, size and mutation times rather than keeping large videos
  /// or entire directory trees in RAM. A changed source cancels publication.
  private struct Stamp: Equatable {
    let device: dev_t, inode: ino_t, size: off_t, kind: mode_t
    let modified: Int, modifiedNanos: Int, changed: Int, changedNanos: Int
    init(_ info: stat) {
      device = info.st_dev
      inode = info.st_ino
      size = info.st_size
      kind = info.st_mode & S_IFMT
      modified = info.st_mtimespec.tv_sec
      modifiedNanos = info.st_mtimespec.tv_nsec
      changed = info.st_ctimespec.tv_sec
      changedNanos = info.st_ctimespec.tv_nsec
    }
    init?(_ url: URL) {
      var info = stat()
      guard lstat(url.path, &info) == 0 else { return nil }
      self.init(info)
    }
  }

  /// Returns the actual Markdown file, including any collision suffix on
  /// its enclosing folder. Never merge with or replace a prior export.
  public func write(in directory: URL, checkpoint: (() throws -> Void)? = nil) throws -> URL {
    let fm = FileManager.default
    let parent = directory.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
    let sourceRoot = source.resourceRoot.standardizedFileURL
    func contains(_ folder: URL, _ url: URL) -> Bool {
      let base = folder.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
      let path = url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
      return path == base || path.hasPrefix(base + "/")
    }
    guard directory.isFileURL, let parentStamp = Stamp(parent), parentStamp.kind == S_IFDIR,
      !LegacyImport.insideDocumentPackage(parent),
      source.isMarkdownFile || !contains(sourceRoot, parent) else {
      throw failure("请选择文档包外的导出文件夹。", "Choose a folder outside any document package.")
    }
    try checkpoint?()
    var references = Set<String>()
    let markdown = try project(&references)
    // An undo-only staged file can share a path with a live file under a
    // linked on-disk directory. Only explicitly selected staged trees win.
    let selected = try staged.selecting(references)
    try checkpoint?()

    // macOS provides a private temporary location on the destination volume.
    // A killed exporter cannot leave a partial folder at the requested path.
    let temporary = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
      appropriateFor: parent, create: true)
    defer { try? fm.removeItem(at: temporary) }
    let stage = temporary.appendingPathComponent("content", isDirectory: true)
    try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    var expected = ["": "directory"]
    var observed = [String: Stamp]()
    var completed = Set<String>()

    func makeFolder(_ path: String) throws {
      guard !path.isEmpty && path != "." && expected[path] == nil else { return }
      try makeFolder((path as NSString).deletingLastPathComponent)
      let folder = try BundleStore.safeURL(path, in: stage)
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      expected[path] = "directory"
    }

    func addFile(_ path: String, bytes: Data? = nil, input: FileHandle? = nil) throws {
      try makeFolder((path as NSString).deletingLastPathComponent)
      let out = try BundleStore.safeURL(path, in: stage)
      let fd = Darwin.open(out.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      let sink = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? sink.close() }
      var hash = SHA256()
      func write(_ chunk: Data) throws {
        try checkpoint?()
        try sink.write(contentsOf: chunk)
        hash.update(data: chunk)
      }
      if let bytes {
        for start in stride(from: bytes.startIndex, to: bytes.endIndex, by: 1024 * 1024) {
          try autoreleasepool { try write(bytes[start..<min(start + 1024 * 1024, bytes.endIndex)]) }
        }
      }
      if let input {
        try AttachmentFileReader.chunks(from: input, write)
      }
      try sink.synchronize()
      expected[path] = hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func verifyOwner() throws {
      guard Stamp(sourceRoot)?.kind == S_IFDIR else { throw changed(source.url.lastPathComponent) }
      if source.isMarkdownFile { return }
      let manifest = try BundleStore.safeURL("manifest.json", in: sourceRoot)
      let bytes = try RecoveryTransaction.currentBytes(manifest)
      if bytes == source.originals["manifest.json"] { return }
      let identity = source.manifest["documentId"].string
      guard let bytes, !identity.isEmpty,
        let current = try? JSONDecoder().decode(JSONValue.self, from: bytes),
        current["documentId"].string == identity else { throw changed(source.url.lastPathComponent) }
    }

    func copy(_ path: String) throws {
      guard completed.insert(path).inserted else { return }
      try checkpoint?()
      try validatePath(path)
      let output = outputPath(path)
      if let bytes = selected.files[path] { try addFile(output, bytes: bytes); return }
      if selected.directories.contains(path) { try makeFolder(output); return }
      if observed.isEmpty { try verifyOwner() }
      let file = try BundleStore.safeURL(path, in: sourceRoot)
      guard let stamp = Stamp(file) else {
        throw failure("找不到导出所需的附件。", "A referenced file is missing.", path)
      }
      observed[path] = stamp
      if stamp.kind == S_IFDIR {
        guard (path.hasPrefix("attachments/") || path.hasPrefix("assets/")),
          !contains(file, parent), !contains(file, stage) else { throw unsafe(path) }
        try makeFolder(output)
        let entries = try fm.contentsOfDirectory(atPath: file.path).sorted()
        for entry in entries where entry != ".DS_Store" { try copy(path + "/" + entry) }
      } else {
        guard stamp.kind == S_IFREG else { throw unsafe(path) }
        let fd = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw changed(path) }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, Stamp(info) == stamp else { throw changed(path) }
        try addFile(output, input: input)
      }
    }

    try addFile(name + ".md", bytes: markdown)
    for path in references.union(selected.files.keys).union(selected.directories).sorted() { try copy(path) }
    guard try BundleDestination.inventory(stage, checkpoint: checkpoint) == expected else {
      throw failure("导出副本校验失败。", "The exported files failed verification.")
    }
    for index in 1...10_000 {
      try checkpoint?()
      let target = parent.appendingPathComponent(name + " Markdown" + (index == 1 ? "" : " \(index)"), isDirectory: true)
      if fm.fileExists(atPath: target.path) { continue }
      if !observed.isEmpty { try verifyOwner() }
      for (path, stamp) in observed {
        guard try Stamp(BundleStore.safeURL(path, in: sourceRoot)) == stamp else { throw changed(path) }
      }
      guard !LegacyImport.insideDocumentPackage(parent),
        let now = Stamp(parent), now.device == parentStamp.device, now.inode == parentStamp.inode else {
        throw changed(parent.lastPathComponent)
      }
      if renamex_np(stage.path, target.path, UInt32(RENAME_EXCL)) == 0 {
        let fd = Darwin.open(parent.path, O_RDONLY | O_CLOEXEC)
        if fd >= 0 { _ = fsync(fd); Darwin.close(fd) }
        return target.appendingPathComponent(name + ".md")
      }
      if errno != EEXIST && errno != ENOTEMPTY { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    throw failure("同名文件夹过多，请选择其他位置。", "Too many names are in use. Choose another folder.")
  }
}
