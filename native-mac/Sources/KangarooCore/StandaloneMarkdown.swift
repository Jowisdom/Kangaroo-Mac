import Darwin
import Foundation
import Markdown

extension LegacyImport {
  /// Shared by name-only workspace enumeration and standalone file access.
  /// An extensionless legacy package needs more than a lone text.md or a
  /// project's manifest.json. Never parse or hydrate a note to classify it.
  public static func isDocumentPackageDirectory(_ directory: URL) -> Bool {
    isDocumentPackageDirectory(directory, addingProjection: false)
  }

  private static func isDocumentPackageDirectory(_ directory: URL, addingProjection: Bool) -> Bool {
    if ["kangaroo", "textbundle"].contains(directory.pathExtension.lowercased()) { return true }
    let prefix = directory.path + "/"
    func has(_ name: String) -> Bool {
      var info = stat()
      return lstat(prefix + name, &info) == 0 && (info.st_mode & S_IFMT) != S_IFDIR
    }
    if addingProjection || has("text.md") || has("text.markdown") {
      return has("document.json") || has("info.json") || has("manifest.json")
    }
    // A missing or custom-named projection does not expose the attachments.
    return has("document.json") && has("manifest.json")
  }

  static func insideDocumentPackage(_ parent: URL, addingProjection: Bool = false) -> Bool {
    // Resolve the existing parent even when Save As names a nonexistent file.
    var directory = parent.resolvingSymlinksInPath().standardizedFileURL
    var projection = addingProjection
    while directory.path != "/" {
      if isDocumentPackageDirectory(directory, addingProjection: projection) { return true }
      directory.deleteLastPathComponent()
      projection = false
    }
    return false
  }
}

/// A standalone file has no manifest, attachment inventory or JSON sidecar.
/// Keep the exact source separately from its editable Markdown projection.
struct StandaloneMarkdown {
  let bytes: Data
  let baseline: String
  let literalBaseline: String
  let source: String
  let bom: Bool
  static let unsafe = BundleFailure("无法安全保留 Markdown 原有格式。修改仍在标签页中，请先导入工作空间或另存为副本。")

  static func read(_ url: URL) throws -> Data {
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    guard attrs[.type] as? FileAttributeType == .typeRegular else {
      throw BundleFailure("请选择普通 Markdown 文件。")
    }
    return try Data(contentsOf: url)
  }

  /// A replacement at the same path can have identical bytes. Check the
  /// open file's identity as well before committing an edit.
  private static func identity(_ info: stat) -> String {
    let born = info.st_birthtimespec
    return "\(info.st_ino):\(born.tv_sec):\(born.tv_nsec)"
  }

  static func readVersion(_ url: URL) throws -> (bytes: Data, identity: String) {
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var before = stat(), after = stat()
    guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG else {
      throw BundleFailure("请选择普通 Markdown 文件。")
    }
    let data = try handle.readToEnd() ?? Data()
    guard lstat(url.path, &after) == 0, after.st_mode & S_IFMT == S_IFREG,
      before.st_dev == after.st_dev, identity(before) == identity(after),
      before.st_size == after.st_size, after.st_size == data.count,
      before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
      before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
    else { throw BundleFileConflict(file: url.lastPathComponent) }
    return (data, identity(before))
  }

  static func checkPath(_ url: URL) throws {
    guard url.isFileURL, LegacyImport.markdownExtensions.contains(url.pathExtension.lowercased()),
      !LegacyImport.insideDocumentPackage(url.deletingLastPathComponent(),
        addingProjection: ["text.md", "text.markdown"].contains(url.lastPathComponent.lowercased()))
    else { throw BundleFailure("请打开完整的文档包，不要单独编辑包内的 Markdown。") }
  }

  init(_ data: Data, document: JSONValue) throws {
    bytes = data
    bom = data.starts(with: [0xef, 0xbb, 0xbf])
    source = try Self.decode(data)
    baseline = try Self.project(document)
    literalBaseline = try Self.project(document, style: .standalone)
  }
  static func decode(_ data: Data) throws -> String {
    let offset = data.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
    guard let text = String(data: data.dropFirst(offset), encoding: .utf8), !text.utf8.contains(0) else {
      throw BundleFailure("Markdown 文件不是有效的 UTF-8 文本，原文件未修改。")
    }
    return text
  }
  static func project(_ document: JSONValue, style: Markdown.ProjectionStyle = .v3TodoDocument) throws -> String {
    var result = try Markdown.render(document, style: style)
    while result.last == "\n" { result.removeLast() }
    return result
  }
  func encoded(_ value: String) -> Data {
    var data = bom ? Data([0xef,0xbb,0xbf]) : Data()
    data.append(contentsOf: value.utf8)
    return data
  }

  /// Map offsets through unchanged runs. Never infer an edit inside a
  /// source-only construct. Reparse the result before permitting a write.
  private static func edits(_ old: [Character], _ new: [Character]) throws -> [(Range<Int>, Range<Int>)] {
    var lo = 0, a = old.count, b = new.count
    while lo < min(a,b), old[lo] == new[lo] { lo += 1 }
    while min(a,b) > lo, old[a-1] == new[b-1] { a -= 1; b -= 1 }
    if lo == a || lo == b { return lo == a && lo == b ? [] : [(lo..<a,lo..<b)] }
    // Bound the work for wholesale replacements, especially pasted documents.
    if max(a,b) - lo > 4096 {
      // Split around a shared line near the midpoint, so a local edit to a
      // lengthy note does not require a quadratic diff of all its formatting.
      let middle = (lo+a)/2
      for index in [middle, (lo+middle)/2, (middle+a)/2] {
        guard let left = old[lo..<index].lastIndex(of: "\n"),
          let right = old[index..<a].firstIndex(of: "\n"), right > left + 5 else { continue }
        let anchor = old[left...right]
        guard let match = new[lo..<b].firstRange(of: anchor) else { continue }
        let before = try edits(Array(old[lo..<left]), Array(new[lo..<match.lowerBound]))
        let after = try edits(Array(old[(right+1)..<a]), Array(new[match.upperBound..<b]))
        func shifted(_ range: Range<Int>, _ amount: Int) -> Range<Int> {
          (range.lowerBound + amount)..<(range.upperBound + amount)
        }
        return before.map { (shifted($0.0, lo), shifted($0.1, lo)) }
          + after.map { (shifted($0.0, right+1), shifted($0.1, match.upperBound)) }
      }
      return [(lo..<a,lo..<b)]
    }
    var removed = Set<Int>(), added = Set<Int>()
    for change in new[lo..<b].difference(from: old[lo..<a]) {
      switch change {
      case .remove(let offset, _, _): removed.insert(lo + offset)
      case .insert(let offset, _, _): added.insert(lo + offset)
      }
    }
    var i = lo, j = lo
    var result: [(Range<Int>, Range<Int>)] = []
    while i < a || j < b {
      let x = i, y = j
      while removed.contains(i) { i += 1 }
      while added.contains(j) { j += 1 }
      if x != i || y != j { result.append((x..<i, y..<j)) }
      if i < a && j < b { i += 1; j += 1 }
      else if i < a || j < b { throw unsafe }
    }
    return result
  }

  func content(for document: JSONValue) throws -> String {
    let expected = try Self.project(document, style: .standalone)
    if expected == literalBaseline { return source }
    // Prefer ordinary punctuation. Fall back to escaping literal Markdown
    // when otherwise a typed line such as "# title" would become a heading.
    for style in [Markdown.ProjectionStyle.v3TodoDocument, .standalone] {
      let before = style == .standalone ? literalBaseline : baseline
      let projection = try Self.project(document, style: style)
      if let result = try patch(before, projection, expected: expected) { return result }
    }
    throw Self.unsafe
  }

  private func patch(_ baseline: String, _ projection: String, expected: String) throws -> String? {
    let old = Array(baseline), new = Array(projection)
    let raw = Array(source)
    let newline: Character = raw.first(where: { $0.isNewline }) ?? "\n"
    let normalized = raw.map { $0 == "\r\n" ? Character("\n") : $0 }
    let format = try Self.edits(old, normalized)
    let changes = try Self.edits(old, new)
    func offset(_ value: Int, right: Bool) -> Int {
      var delta = 0
      for (a,b) in format {
        if value < a.lowerBound { break }
        if value == a.lowerBound { return right && a.isEmpty ? b.upperBound : b.lowerBound }
        if value < a.upperBound { return right ? b.upperBound : b.lowerBound }
        delta = b.upperBound - a.upperBound
      }
      return value + delta
    }
    for preferRight in [false,true] {
      var result = raw
      var previous = raw.count
      for (a,b) in changes.reversed() {
        let start = offset(a.lowerBound, right: a.isEmpty ? preferRight : true)
        let end = a.isEmpty ? start : offset(a.upperBound, right: false)
        guard start <= end, end <= previous else { return nil }
        result.replaceSubrange(start..<end, with: new[b].map { $0 == "\n" ? newline : $0 })
        previous = start
      }
      let candidate = String(result)
      if let parsed = try? MarkdownImport.parse(candidate),
        try Self.project(parsed, style: .standalone) == expected { return candidate }
    }
    return nil
  }

  /// Only rewrite parsed destinations, leaving fenced code and link labels alone.
  func rebased(_ text: String, from root: URL, to folder: URL, pending: Set<String>) throws -> String {
    guard root.standardizedFileURL.path != folder.standardizedFileURL.path else { return text }
    var bytes = Array(text.utf8)
    let lines = [0] + bytes.indices.filter { bytes[$0] == 10 }.map { $0 + 1 }
    func offset(_ location: SourceLocation) throws -> Int {
      guard lines.indices.contains(location.line - 1) else { throw Self.unsafe }
      return min(bytes.count, lines[location.line-1] + max(0,location.column-1))
    }
    var edits: [(Range<Int>, String)] = []
    func visit(_ node: Markup) throws {
      if let href = (node as? Link)?.destination ?? (node as? Image)?.source, let range = node.range,
        !href.isEmpty, !href.hasPrefix("/"), !href.hasPrefix("~"), URL(string: href)?.scheme == nil {
        let path = String(href.prefix(while: { $0 != "?" && $0 != "#" }))
        // Existing files stay in the old folder. Staged files are published
        // beside the new Markdown file and keep their original relative href.
        if !path.isEmpty && !pending.contains(path.removingPercentEncoding ?? path) {
          let start = try offset(range.lowerBound), end = try offset(range.upperBound)
          let raw = String(decoding: bytes[start..<end], as: UTF8.self)
          guard let open = raw.range(of: "](", options: .backwards),
            let match = raw.range(of: href, range: open.upperBound..<raw.endIndex)
          else { throw Self.unsafe }
          let i = start + raw[..<match.lowerBound].utf8.count
          let destination = root.appendingPathComponent(path.removingPercentEncoding ?? path)
          let relative = AttachmentReferences.encodedRelativePath(destination, from: folder)
          edits.append((i..<i+href.utf8.count, (relative.isEmpty ? "." : relative) + href.dropFirst(path.count)))
        }
      }
      for child in node.children { try visit(child) }
    }
    try visit(Document(parsing: text, options: [.disableSmartOpts]))
    for (range, replacement) in edits.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
      bytes.replaceSubrange(range, with: replacement.utf8)
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  static func publish(_ data: Data, at url: URL, expected: Data?, expectedIdentity: String? = nil,
    resources: AssetTree, beforeWrite: ((Int) throws -> Void)? = nil) throws -> String {
    let conflict = BundleFileConflict(file: url.lastPathComponent)
    func verifyLocation() throws {
      do { try checkPath(url) }
      catch where expected != nil { throw conflict }
    }
    try verifyLocation()
    var error: NSError?
    var result: Result<String, Error> = .failure(conflict)
    NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { target in
      result = Result {
        let fm = FileManager.default, folder = target.deletingLastPathComponent()
        guard target.standardizedFileURL.path == url.standardizedFileURL.path else { throw conflict }
        func verify(_ location: URL) throws {
          if let expected {
            guard let version = try? readVersion(location), version.bytes == expected,
              expectedIdentity == nil || version.identity == expectedIdentity else { throw conflict }
          } else if fm.fileExists(atPath: location.path) { throw conflict }
        }
        try verify(target)
        let temp = folder.appendingPathComponent(".kangaroo-" + UUID().uuidString + ".tmp")
        try data.write(to: temp, options: .withoutOverwriting)
        var ownsTemp = true
        defer { if ownsTemp { try? fm.removeItem(at: temp) } }
        if expected != nil, let mode = try fm.attributesOfItem(atPath: target.path)[.posixPermissions] {
          try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: temp.path)
        }
        let handle = try FileHandle(forWritingTo: temp)
        try handle.synchronize()
        var staged = stat()
        guard fstat(handle.fileDescriptor, &staged) == 0 else { throw conflict }
        try handle.close()
        try beforeWrite?(0)
        try verify(target)
        try resources.validate()
        var paths = resources.directories
        for path in Set(resources.files.keys).union(paths) {
          var parent = (path as NSString).deletingLastPathComponent
          while !parent.isEmpty {
            paths.insert(parent)
            parent = (parent as NSString).deletingLastPathComponent
          }
        }
        let directories = try DirectoryTransaction.prepare(paths, root: folder)
        var created: [DirectoryTransaction] = []
        var written: [(URL, Data)] = []
        do {
          for directory in directories where !directory.existed {
            try directory.create(in: folder)
            created.append(directory)
          }
          for path in resources.files.keys.sorted() {
            let file = try BundleStore.safeURL(path, in: folder)
            let bytes = resources.files[path]!
            if let existing = try RecoveryTransaction.currentBytes(file) {
              guard existing == bytes else { throw BundleFailure("文件已存在，请重新插入附件：" + path) }
              continue
            }
            try bytes.write(to: file, options: .withoutOverwriting)
            written.append((file,bytes))
          }
          try verifyLocation()
          try verify(target)
          try beforeWrite?(1)
          // Plain rename would discard a sync client's edit made after verify().
          // Never fall back to overwriting on a volume without atomic exchange.
          let flags = expected == nil ? UInt32(RENAME_EXCL) : UInt32(RENAME_SWAP)
          guard renamex_np(temp.path, target.path, flags) == 0 else {
            let code = errno
            if code == EEXIST || code == ENOENT || code == ENOTSUP || code == EINVAL || code == EOPNOTSUPP {
              throw conflict
            }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
          }
          ownsTemp = false
        } catch {
          for (file, bytes) in written where (try? read(file)) == bytes { try? fm.removeItem(at: file) }
          for directory in created.reversed() { try? directory.rollback(in: folder) }
          throw error
        }
        // A published document may already reference these resources, so
        // verification after rename must not use pre-commit rollback.
        let fd = Darwin.open(folder.path, O_RDONLY)
        if fd >= 0 { _ = fsync(fd); Darwin.close(fd) }
        do {
          for (path, bytes) in resources.files {
            guard try RecoveryTransaction.currentBytes(BundleStore.safeURL(path, in: folder)) == bytes
            else { throw conflict }
          }
          for path in resources.directories {
            guard try DirectoryTransaction.exists(BundleStore.safeURL(path, in: folder)) else { throw conflict }
          }
          guard let saved = try? readVersion(target), saved.bytes == data,
            saved.identity == identity(staged) else { throw conflict }
          if expected != nil {
            try verify(temp)
            try? fm.removeItem(at: temp)
          }
          return saved.identity
        } catch {
          guard expected != nil else { throw error }
          throw BundleFileConflict.preservingDisplacedItem(temp, beside: target)
        }
      }
    }
    if let error { throw error }
    return try result.get()
  }
}
