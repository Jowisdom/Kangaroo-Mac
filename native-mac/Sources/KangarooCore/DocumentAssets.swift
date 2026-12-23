import Foundation

/// Local media and attachment links share the existing bundle-relative URL format.
/// Clipboard bytes are captured at copy time, including files not yet saved to disk.
public enum DocumentAssets {
  public static func remoteURL(_ value: String) -> URL? {
    guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
      ["http", "https"].contains(scheme), url.user == nil, url.password == nil,
      url.host?.isEmpty == false else { return nil }
    return url
  }

  public static func relativePath(_ reference: String) throws -> String? {
    if reference.isEmpty { return nil }
    if let scheme = URL(string: reference)?.scheme?.lowercased() {
      if ["http", "https", "mailto", "tel", "data"].contains(scheme) { return nil }
      throw BundleFailure("附件不是文档内的相对路径：\(reference)")
    }
    let pathPart = String(reference.prefix(while: { $0 != "?" && $0 != "#" }))
    guard let path = pathPart.removingPercentEncoding,
      !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"),
      !path.contains("//"), !path.hasSuffix("/"),
      !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }),
      ["attachments/", "assets/"].contains(where: { path.hasPrefix($0) })
    else { throw BundleFailure("附件路径无效：\(reference)") }
    return path
  }

  public static func encodedPath(_ path: String) -> String {
    path.addingPercentEncoding(
      withAllowedCharacters: CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/"))
      ?? path
  }

  /// Transform only media URLs and local attachment links, retaining every other field.
  public static func map(
    _ nodes: [JSONValue], regenerateNodeIDs: Bool = true, copiedReference: (String) -> Bool = { _ in false },
    reference: (String) throws -> String
  ) throws
    -> [JSONValue]
  {
    let mapped = try nodes.map { node in
      var result = node
      let key: String? =
        node.type == "image"
        ? "src"
        : ["kangarooAttachment", "kangarooPdf", "kangarooVideo"].contains(node.type) ? "href" : nil
      if let key {
        let old = node["attrs"][key].string
        let next = try reference(old)
        result["attrs"][key] = .string(next)
        if next != old || copiedReference(old) {
          // Filesystem identities belong to the original file, not its new copy.
          if node["attrs"]["identity"] != .null { result["attrs"]["identity"] = .null }
          if regenerateNodeIDs && node["attrs"]["id"] != .null {
            result["attrs"]["id"] = .string(UUID().uuidString.lowercased())
          }
        }
      }
      if case .array = node["marks"] {
        result["marks"] = .array(
          try node["marks"].array.map { mark in
            var next = mark
            let href = mark["attrs"]["href"].string
            let decoded = href.removingPercentEncoding ?? href
            if mark.type == "link",
              decoded.hasPrefix("attachments/") || decoded.hasPrefix("assets/")
            {
              next["attrs"]["href"] = .string(try reference(href))
            }
            return next
          })
      }
      if case .array = node["content"] {
        result["content"] = .array(
          try map(node.children, regenerateNodeIDs: regenerateNodeIDs, copiedReference: copiedReference, reference: reference))
      }
      return result
    }
    return EditableLinks.retargetSources(original: nodes, mapped: mapped)
  }

  public static func references(in nodes: [JSONValue], allowExternal: Bool = false) throws -> Set<String> {
    var paths = Set<String>()
    _ = try map(nodes) { value in
      if allowExternal {
        if let path = try? relativePath(value) { paths.insert(path) }
      } else if let path = try relativePath(value) { paths.insert(path) }
      return value
    }
    return paths
  }

  public static func capture(_ nodes: [JSONValue], root: URL, staged: [String: Data] = [:]) throws
    -> [String: Data]
  {
    var result: [String: Data] = [:]
    for path in try references(in: nodes) {
      if let bytes = staged[path] {
        result[path] = bytes
        continue
      }
      let url = try BundleStore.safeURL(path, in: root)
      guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
        throw BundleFailure("暂不支持复制目录附件：\(path)")
      }
      result[path] = try Data(contentsOf: url)
    }
    return result
  }

  /// Foreign bytes receive an independent file, preserving the basename when available.
  public static func transplant(
    _ nodes: [JSONValue], bytes: [String: Data], into root: URL,
    staged: [String: Data], sameBundle: Bool
  ) throws -> (nodes: [JSONValue], staged: [String: Data]) {
    var assets = staged
    var rewritten: [String: String] = [:]
    var copied = Set<String>()
    let result = try map(nodes, copiedReference: { copied.contains($0) }) { value in
      guard let path = try relativePath(value) else { return value }
      if let replacement = rewritten[path] {
        if !sameBundle || replacement != value { copied.insert(value) }
        return replacement
      }
      let source = bytes[path]
      if sameBundle {
        let existing = assets[path] ?? (try? Data(contentsOf: BundleStore.safeURL(path, in: root)))
        if let existing, source == nil || source == existing {
          rewritten[path] = value
          return value
        }
      }
      guard let source else { throw BundleFailure("剪贴板缺少附件文件：\(path)。请重新复制。") }
      let name = URL(fileURLWithPath: path).lastPathComponent
      let destination = try AttachmentNames.unique(
        filename: name, root: root, staged: assets, image: AttachmentNames.isImageFilename(name))
      copied.insert(value)
      assets[destination] = source
      rewritten[path] = encodedPath(destination)
      return encodedPath(destination)
    }
    return (result, assets)
  }

  public static func uniquePath(
    filename: String, root: URL, staged: [String: Data], directories: Set<String> = []
  ) throws
    -> String
  {
    try AttachmentNames.unique(
      filename: filename, root: root, staged: staged, directories: directories)
  }
}
