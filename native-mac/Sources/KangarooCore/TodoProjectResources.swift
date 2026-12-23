import Foundation

extension BundleStore {
  /// Publish only into the private staging bundle. v3 retains the two historical
  /// resource trees and any protected import, even when a task uses one file.
  public func copyTodoProjectResources(_ task: JSONValue, editorDocument: JSONValue?, staged: AssetTree, includeBundleResources: Bool,
    into destination: URL) throws -> JSONValue {
    let fm = FileManager.default
    try staged.validate()
    func copy(_ relative: String, as output: String) throws {
      let source = try BundleStore.safeURL(relative, in: url)
      guard fm.fileExists(atPath: source.path) else { return }
      let target = try BundleStore.safeURL(output, in: destination)
      let type = try fm.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType
      if type == .typeDirectory {
        let before = try BundleDestination.inventory(source)
        if fm.fileExists(atPath: target.path) {
          for child in try fm.contentsOfDirectory(atPath: source.path) {
            try copy(relative + "/" + child, as: output + "/" + child)
          }
        } else {
          try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
          try fm.copyItem(at: source, to: target)
          guard try BundleDestination.inventory(target) == before else { throw BundleFailure("复制时附件目录发生变化。") }
        }
        guard try BundleDestination.inventory(source) == before else { throw BundleFailure("复制时附件目录发生变化。") }
      } else if type == .typeRegular {
        if !fm.fileExists(atPath: target.path) {
          try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
          try fm.copyItem(at: source, to: target)
        }
        guard fm.contentsEqual(atPath: source.path, andPath: target.path) else { throw BundleFailure("复制时附件内容发生变化。") }
      } else { throw BundleFailure("暂不支持符号链接或特殊附件。") }
    }
    if includeBundleResources {
      try copy("images", as: "images")
      try copy("assets", as: "assets")
      if case .array = manifest["protectedAttachments"] { try copy("attachments", as: "attachments") }
    }
    try fm.createDirectory(at: BundleStore.safeURL("attachments/images", in: destination), withIntermediateDirectories: true)
    var images = Set<String>()
    func normalizeImages(_ node: JSONValue) throws -> JSONValue {
      var result = node
      if node.type == "image" {
        let raw = node["attrs"]["src"].string
        if !raw.isEmpty, URL(string: raw)?.scheme == nil {
          var path = (raw.removingPercentEncoding ?? raw).replacingOccurrences(of: "\\", with: "/")
          if path.hasPrefix("./") { path.removeFirst(2) }
          if let prefix = ["attachments/images/","images/","assets/","attachments/"].first(where: { path.hasPrefix($0) }) {
            path.removeFirst(prefix.count)
          }
          _ = try BundleStore.safeURL(path, in: url)
          guard let first = path.split(separator: "/").first else { throw BundleFailure("图片路径无效。") }
          images.insert(String(first))
          result["attrs"]["src"] = .string("attachments/images/" + path)
        }
      }
      if case .array = node["content"] { result["content"] = .array(try node.children.map(normalizeImages)) }
      return result
    }
    let result = try normalizeImages(task)
    var stagedCopy = AssetTree()
    for image in images {
      let target = "attachments/images/" + image
      for dir in ["attachments/images","images","assets","attachments"] {
        let relative = dir + "/" + image
        let source = try BundleStore.safeURL(relative, in: url)
        let pending = staged.subtree(relative)
        if fm.fileExists(atPath: source.path) || !pending.files.isEmpty || !pending.directories.isEmpty {
          try copy(relative, as: target)
          try stagedCopy.merge(pending.remapped(from: relative, to: target))
          break
        }
      }
    }
    func attachmentRoots(_ node: JSONValue, into roots: inout Set<String>) throws {
      var values = node["marks"].array.filter { $0.type == "link" }.map { $0["attrs"]["href"].string }
      if ["kangarooAttachment","kangarooPdf","kangarooVideo"].contains(node.type) { values.append(node["attrs"]["href"].string) }
      for value in values {
        let path = value.removingPercentEncoding ?? value
        guard path.hasPrefix("attachments/") || path.hasPrefix("assets/"),
          let relative = try DocumentAssets.relativePath(value) else { continue }
        let parts = relative.split(separator: "/")
        if parts.count >= 2 && !(parts[0] == "attachments" && parts[1] == "images") {
          roots.insert(parts[0] + "/" + parts[1])
        }
      }
      for child in node.children { try attachmentRoots(child, into: &roots) }
    }
    var roots = Set<String>()
    try attachmentRoots(result, into: &roots)
    if let editorDocument { try attachmentRoots(editorDocument, into: &roots) }
    for root in roots {
      try copy(root, as: root)
      try stagedCopy.merge(staged.subtree(root))
    }
    try stagedCopy.write(into: destination)
    return result
  }
}
