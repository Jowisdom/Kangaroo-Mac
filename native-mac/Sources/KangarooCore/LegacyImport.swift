import Darwin
import Foundation

/// Import publishes a new document only after resources and hashes have been
/// verified. The source is read-only, including older bundles with no rich JSON.
public enum LegacyImport {
  public static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]
  private static let metadata: Set<String> = [
    "text.md", "text.markdown", "document.json", "manifest.json", "info.json",
  ]
  public static func requiresImport(_ url: URL) -> Bool {
    let ext = url.pathExtension.lowercased()
    if markdownExtensions.contains(ext) || ext == "textbundle" { return true }
    guard ext == "kangaroo" else { return false }
    let manifest =
      (try? JSONDecoder().decode(
        JSONValue.self, from: Data(contentsOf: url.appendingPathComponent("manifest.json"))))
      ?? .null
    let document = manifest["document"]["file"].string
    return !FileManager.default.fileExists(
      atPath: url.appendingPathComponent(document.isEmpty ? "document.json" : document).path)
  }
  public static func suggestedDestination(for source: URL) -> URL {
    let parent = source.deletingLastPathComponent()
    let stem =
      source.deletingPathExtension().lastPathComponent
      + (source.pathExtension.lowercased() == "kangaroo" ? "-imported" : "")
    var index = 0
    while true {
      let url = parent.appendingPathComponent(
        stem + (index == 0 ? "" : String(format: "-%02d", index)) + ".kangaroo")
      if !FileManager.default.fileExists(atPath: url.path) { return url }
      index += 1
    }
  }
  public static func importDocument(
    from input: URL, to output: URL? = nil, folderRoot: URL? = nil,
    linkedBundles: [String: URL] = [:], markdownSnapshot: JSONValue? = nil,
    staged: AssetTree = AssetTree(), checkpoint: ((String) throws -> Void)? = nil
  ) throws -> BundleStore {
    let source = input.standardizedFileURL
    let target = (output ?? suggestedDestination(for: source)).standardizedFileURL
    let fm = FileManager.default
    let isDirectory = try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
    let ext = source.pathExtension.lowercased()
    let textBundleDirectory = isDirectory && (["textbundle", "kangaroo"].contains(ext)
      || ["text.md", "text.markdown"].contains { fm.fileExists(atPath: source.appendingPathComponent($0).path) })
    guard
      isDirectory ? textBundleDirectory : markdownExtensions.contains(ext),
      target.pathExtension.lowercased() == "kangaroo"
    else { throw BundleFailure("请选择 Markdown、TextBundle 或 Kangaroo 文档。") }
    let sourceDirectory = isDirectory ? source : source.deletingLastPathComponent()
    let base = isDirectory ? source : folderRoot ?? sourceDirectory
    guard target.path != source.path, !target.path.hasPrefix(source.path + "/"),
      !source.path.hasPrefix(target.path + "/"), !fm.fileExists(atPath: target.path)
    else { throw BundleFailure("导入副本必须使用新的 .kangaroo 路径，不能覆盖原文档。") }
    guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
      throw BundleFailure("不能导入符号链接。")
    }
    let inventory = isDirectory ? try BundleDestination.inventory(source, checkpoint: { try checkpoint?("inventory") }) : nil
    var observed: [String: Data] = [:]
    func read(_ path: String) throws -> Data {
      let url = try BundleStore.safeURL(path, in: base)
      let data = try Data(contentsOf: url)
      observed[path] = data
      return data
    }
    var manifest: JSONValue = .object([:])
    if isDirectory, fm.fileExists(atPath: base.appendingPathComponent("manifest.json").path) {
      manifest = try JSONDecoder().decode(JSONValue.self, from: read("manifest.json"))
      guard manifest["formatVersion"].int <= 2 else { throw BundleFailure("文档格式较新，不能自动转换。") }
    }
    let docPath =
      manifest["document"]["file"].string.isEmpty
      ? "document.json" : manifest["document"]["file"].string
    let mdPath: String
    if !isDirectory {
      guard source.path.hasPrefix(base.path + "/") else { throw BundleFailure("Markdown 不在导入目录内。") }
      mdPath = String(source.path.dropFirst(base.path.count + 1))
    } else if !manifest["markdown"]["file"].string.isEmpty {
      mdPath = manifest["markdown"]["file"].string
    } else {
      mdPath =
        fm.fileExists(atPath: base.appendingPathComponent("text.md").path)
        ? "text.md" : "text.markdown"
    }
    let mdData = try read(mdPath)
    guard String(data: mdData, encoding: .utf8) != nil else {
      throw BundleFailure("Markdown 文件不是有效的 UTF-8 文本，原文件未修改。")
    }
    var document: JSONValue
    var databaseRecord: LegacyDatabase.Record?
    let hasJSON = isDirectory && fm.fileExists(atPath: base.appendingPathComponent(docPath).path)
    if hasJSON {
      let data = try read(docPath)
      document = try JSONDecoder().decode(JSONValue.self, from: data)
      guard document.type == "doc", case .array = document["content"] else {
        throw BundleFailure("富文档 JSON 无效，不能用 Markdown 覆盖。")
      }
      for (key, bytes) in [("document", data), ("markdown", mdData)] {
        let expected = manifest[key]["sha256"].string
        guard expected.isEmpty || expected == BundleStore.hash(bytes) else {
          throw BundleFailure("文档存在外部修改冲突，请先处理 \(key) 的版本差异。原文件未修改。")
        }
      }
    } else if ext == "kangaroo", let record = try LegacyDatabase.read(source) {
      try LegacyDatabase.validateMissingDocument(record, manifest: manifest)
      guard record.manifest["formatVersion"].int <= 2 else {
        throw BundleFailure("旧数据库文档使用了较新的格式，未自动导入。")
      }
      databaseRecord = record
      document = record.document
      manifest = .object(
        record.manifest.object.merging(manifest.object) { _, existing in existing })
    } else {
      guard manifest["document"]["sha256"].string.isEmpty else {
        throw BundleFailure("清单记录的富文档文件缺失，数据库中也未找到；不能把 Markdown 投影当成完整文档导入。原文件未修改。")
      }
      document = try markdownSnapshot ?? MarkdownImport.parse(StandaloneMarkdown.decode(mdData))
    }
    let staging = target.deletingLastPathComponent().appendingPathComponent(
      ".kangaroo-import-" + UUID().uuidString)
    try fm.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: staging) }
    try fm.createDirectory(
      at: staging.appendingPathComponent("attachments/images"), withIntermediateDirectories: true)
    var mapping: [String: String] = [:]
    if !staged.files.isEmpty || !staged.directories.isEmpty {
      let selected = try staged.selecting(DocumentAssets.references(in: document.children, allowExternal: true))
      try selected.write(into: staging)
      for key in Set(selected.files.keys).union(selected.directories) { mapping[key] = key }
    }
    var copied: [String: String] = [:]
    func unique(_ desired: String) -> String {
      var result = desired
      var index = 0
      while fm.fileExists(atPath: staging.appendingPathComponent(result).path) {
        index += 1
        let url = URL(fileURLWithPath: desired)
        let suffix = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        result =
          (desired as NSString).deletingPathExtension + String(format: "-%02d", index) + suffix
      }
      return result
    }
    func isImage(_ path: String) -> Bool {
      [
        "png", "jpg", "jpeg", "gif", "webp", "avif", "bmp", "svg", "tiff", "tif", "ico", "heic",
        "heif",
      ].contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }
    func copy(_ relative: String, destination: String? = nil) throws {
      if mapping[relative] != nil { return }
      if folderRoot != nil { try checkpoint?("resource") }
      let from = try BundleStore.safeURL(relative, in: base)
      let attributes = try from.resourceValues(forKeys: [
        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
      ])
      guard attributes.isSymbolicLink != true else { throw BundleFailure("附件包含符号链接：\(relative)") }
      let path =
        destination
        ?? unique("attachments/" + (isImage(relative) ? "images/" : "") + from.lastPathComponent)
      let to = try BundleStore.safeURL(path, in: staging)
      mapping[relative] = path
      if attributes.isDirectory == true {
        guard
          !staging.resolvingSymlinksInPath().path.hasPrefix(
            from.resolvingSymlinksInPath().path + "/")
        else {
          throw BundleFailure("导入目标不能位于需要复制的附件目录中。")
        }
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        for child in try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil).sorted(
          by: { $0.lastPathComponent < $1.lastPathComponent })
        {
          try copy(
            relative + "/" + child.lastPathComponent,
            destination: path + "/" + child.lastPathComponent)
        }
      } else {
        guard attributes.isRegularFile == true else { throw BundleFailure("附件不是普通文件：\(relative)") }
        let bytes = try read(relative)
        try fm.createDirectory(
          at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try BundleStore.atomicWrite(bytes, to: to)
        let digest = BundleStore.hash(bytes)
        guard BundleStore.hash(try Data(contentsOf: to)) == digest else {
          throw BundleFailure("附件副本校验失败。")
        }
        copied[path] = digest
      }
    }
    if isDirectory, let inventory {
      let excluded = metadata.union([docPath, mdPath])
      for relative in inventory.keys.sorted()
      where !relative.isEmpty && !excluded.contains(relative) {
        if relative == "assets" || relative == "images" || relative == "attachments"
          || relative == "attachments/images"
        {
          continue
        }
        if mapping[relative] != nil { continue }
        // Children of resource roots are flattened like the original TextBundle importer.
        let parent = (relative as NSString).deletingLastPathComponent
        if parent.isEmpty
          || ["assets", "images", "attachments", "attachments/images"].contains(parent)
        {
          try copy(relative)
        }
      }
    }
    func rewrite(_ value: String, required: Bool) throws -> String {
      guard !value.isEmpty, !value.hasPrefix("#"), !value.hasPrefix("//") else { return value }
      if let scheme = URL(string: value)?.scheme, scheme.lowercased() != "file" { return value }
      let fragmentIndex = value.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? value.endIndex
      let suffix = String(value[fragmentIndex...])
      let raw = String(value[..<fragmentIndex])
      let decoded: String
      if raw.hasPrefix("file:"), let url = URL(string: raw) {
        decoded = url.path
      } else {
        decoded = (raw.removingPercentEncoding ?? raw).replacingOccurrences(of: "\\ ", with: " ")
      }
      let resolved =
        decoded.hasPrefix("/")
        ? URL(fileURLWithPath: decoded).standardizedFileURL
        : sourceDirectory.appendingPathComponent(decoded).standardizedFileURL
      let basePath = base.path
      if !isDirectory, folderRoot == nil, resolved.path == source.path {
        return "." + suffix
      }
      if folderRoot != nil {
        // A batch is staged with the final directory structure. Links stay
        // relative when the verified packages are moved to their destinations.
        if let linked = linkedBundles[resolved.path] {
          let from = target.pathComponents, to = linked.pathComponents
          let common = zip(from, to).prefix { $0 == $1 }.count
          let path = Array(repeating: "..", count: from.count - common) + to.dropFirst(common)
          return DocumentAssets.encodedPath(path.isEmpty ? "." : path.joined(separator: "/")) + suffix
        }
        guard resolved.path.hasPrefix(basePath + "/"), fm.fileExists(atPath: resolved.path),
          !markdownExtensions.contains(resolved.pathExtension.lowercased()) else { return value }
      }
      guard resolved.path.hasPrefix(basePath + "/") else {
        throw BundleFailure("附件位于导入目录之外：\(value)。请把资源放在文档目录内后再导入。")
      }
      let relative = String(resolved.path.dropFirst(basePath.count + 1))
      if mapping[relative] == nil {
        guard fm.fileExists(atPath: resolved.path) else {
          if required { throw BundleFailure("缺少附件：\(value)。未生成不完整的文档。") }
          return value
        }
        try copy(relative)
      }
      return DocumentAssets.encodedPath(mapping[relative]!) + suffix
    }
    func transform(_ node: JSONValue) throws -> JSONValue {
      var result = node
      if node.type == "image" {
        result["attrs"]["src"] = .string(try rewrite(node["attrs"]["src"].string, required: true))
      } else if ["kangarooAttachment", "kangarooPdf", "kangarooVideo"].contains(node.type) {
        result["attrs"]["href"] = .string(try rewrite(node["attrs"]["href"].string, required: true))
      }
      if case .array = node["marks"] {
        result["marks"] = .array(
          try node["marks"].array.map { mark in
            guard mark.type == "link" else { return mark }
            var next = mark
            let href = mark["attrs"]["href"].string
            let replacement = try rewrite(
              href, required: href.hasPrefix("assets/") || href.hasPrefix("attachments/"))
            next["attrs"]["href"] = .string(replacement)
            if replacement != href, let link = MarkdownLinkSource(node["text"].string),
              link.href == href
            {
              result["text"] = .string(link.retarget(replacement))
            }
            return next
          })
      }
      if case .array = node["content"] {
        result["content"] = .array(try node.children.map(transform))
      }
      return result
    }
    document = try transform(document)
    try DocumentModel.validate(document)
    try checkpoint?("copied")
    let json = try document.encoded()
    let projection = Data(try Markdown.render(document).utf8)
    let timestamp = ISO8601DateFormatter().string(from: Date())
    manifest["format"] = .string("kangaroo")
    manifest["formatVersion"] = .number(2)
    manifest["documentFormat"] = .string("tiptap-json")
    manifest["documentId"] = .string(UUID().uuidString.lowercased())
    manifest["title"] = .string((folderRoot == nil ? source : target).deletingPathExtension().lastPathComponent)
    manifest["createdAt"] = .string(timestamp)
    manifest["updatedAt"] = .string(timestamp)
    manifest["revision"] = .number(1)
    manifest["document"] = .object([
      "file": .string("document.json"), "sha256": .string(BundleStore.hash(json)),
      "revision": .number(1),
    ])
    manifest["markdown"] = .object([
      "file": .string("text.md"), "sha256": .string(BundleStore.hash(projection)),
      "generatedFromRevision": .number(1),
    ])
    manifest["nativeImport"] = .object([
      "sourcePath": .string(source.path), "importedAt": .string(timestamp),
      "sourceMarkdownSHA256": .string(BundleStore.hash(mdData)),
    ])
    manifest["protectedAttachments"] = .array(
      try fm.contentsOfDirectory(atPath: staging.appendingPathComponent("attachments").path).filter
      { $0 != "images" }.sorted().map(JSONValue.string))
    // Keep the exact source projection and TextBundle info in the copy as well.
    try fm.createDirectory(
      at: staging.appendingPathComponent("import-source"), withIntermediateDirectories: true)
    try BundleStore.atomicWrite(mdData, to: staging.appendingPathComponent("import-source/text.md"))
    if isDirectory, fm.fileExists(atPath: base.appendingPathComponent("info.json").path) {
      try BundleStore.atomicWrite(
        read("info.json"), to: staging.appendingPathComponent("import-source/info.json"))
    }
    try BundleStore.atomicWrite(json, to: staging.appendingPathComponent("document.json"))
    try BundleStore.atomicWrite(projection, to: staging.appendingPathComponent("text.md"))
    if let inventory, ext != "kangaroo" {
      var metadata: JSONValue = .object([
        "sourcePath": .string(source.path), "sourceDigest": .string(try TextBundleSource.digest(inventory)),
        "importedAt": .string(timestamp),
      ])
      if let info = observed["info.json"] {
        if let decoded = try? JSONDecoder().decode(JSONValue.self, from: info) {
          metadata["sourceInfo"] = decoded
        } else {
          metadata["sourceInfoRaw"] = .string(String(decoding: info, as: UTF8.self))
        }
      }
      manifest["textbundleImport"] = metadata
    }
    try BundleStore.atomicWrite(
      manifest.encoded(), to: staging.appendingPathComponent("manifest.json"))
    let verified = try BundleStore(url: staging)
    guard verified.warning == nil, verified.originalDocument == document else {
      throw BundleFailure("导入副本未通过文档校验。")
    }
    try checkpoint?("publish")
    if let databaseRecord, try LegacyDatabase.read(source) != databaseRecord {
      throw BundleFailure("导入期间旧数据库中的文档发生变化，未提交副本。")
    }
    if let inventory, try BundleDestination.inventory(source, checkpoint: { try checkpoint?("verify") }) != inventory {
      throw BundleFailure("导入期间原文档发生变化，未提交副本。")
    }
    for (path, bytes) in observed {
      guard try Data(contentsOf: BundleStore.safeURL(path, in: base)) == bytes else {
        throw BundleFailure("导入期间原文件发生变化：\(path)")
      }
    }
    for (path, hash) in copied {
      guard BundleStore.hash(try Data(contentsOf: BundleStore.safeURL(path, in: staging))) == hash
      else { throw BundleFailure("附件副本发生变化：\(path)") }
    }
    guard renamex_np(staging.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
      throw BundleFailure("无法提交导入副本：\(String(cString: strerror(errno)))。原文件未修改。")
    }
    let fd = Darwin.open(target.deletingLastPathComponent().path, O_RDONLY)
    if fd >= 0 {
      _ = fsync(fd)
      _ = close(fd)
    }
    return try BundleStore(url: target)
  }
}
