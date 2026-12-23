import Foundation

public enum MediaEditing {
  public static let types: Set<String> = [
    "image", "kangarooAttachment", "kangarooPdf", "kangarooVideo",
  ]
  public static let selectableTypes = types.union(["horizontalRule", "kangarooBlockMath"])
  /// v3 stores media as blocks. Earlier bundles could put the same nodes
  /// inside paragraphs, headings and code blocks. Return nil for a clean tree.
  public static func liftingInlineMedia(in document: JSONValue) -> JSONValue? {
    func split(_ block: JSONValue) -> [JSONValue] {
      var result: [JSONValue] = []
      var buffer: [JSONValue] = []
      var template = block.object
      var attrs = block["attrs"].object
      if attrs.removeValue(forKey: "id") != nil {
        // A split block cannot donate its identifier to multiple text runs.
        template["attrs"] = attrs.isEmpty ? nil : .object(attrs)
      }
      func flush() {
        guard !buffer.isEmpty else { return }
        template["content"] = .array(buffer)
        result.append(.object(template))
        buffer = []
      }
      for child in block.children {
        if types.contains(child.type) {
          flush()
          var card = child.object
          if !child["marks"].array.isEmpty { card.removeValue(forKey: "marks") }
          result.append(.object(card))
        } else {
          buffer.append(child)
        }
      }
      flush()
      return result
    }

    func visit(_ parent: JSONValue) -> JSONValue? {
      let children = parent.children
      var replacement: [JSONValue] = []
      var start = 0
      for (index, child) in children.enumerated() {
        if child.children.isEmpty { continue }
        let nodes: [JSONValue]
        if DocumentModel.isTextBlock(child) {
          guard child.children.contains(where: { types.contains($0.type) }) else { continue }
          nodes = split(child)
        } else if let changed = visit(child) {
          nodes = [changed]
        } else { continue }
        replacement.append(contentsOf: children[start..<index])
        replacement.append(contentsOf: nodes)
        start = index + 1
      }
      guard start > 0 else { return nil }
      replacement.append(contentsOf: children[start...])
      if ["listItem", "taskItem"].contains(parent.type), replacement.first?.type != "paragraph" {
        replacement.insert(.paragraph(), at: 0)
      }
      var updated = parent
      updated["content"] = .array(replacement)
      return updated
    }
    return visit(document)
  }

  public static func range(in document: JSONValue, path: [Int]) throws -> Range<Int> {
    guard !path.isEmpty,
      selectableTypes.contains(document.node(at: path).type)
    else {
      throw BundleFailure("选中的媒体块已不存在。")
    }
    let start = try DocumentModel.position(in: document, path: path, offset: 0) - 1
    return start..<(start + DocumentModel.nodeSize(document.node(at: path)))
  }
  /// Match the editor's dropPoint for a closed block slice. Walk up past
  /// text and list parents that cannot accept the block at this index.
  public static func dropPosition(in document: JSONValue, node: JSONValue, at position: Int) throws -> Int? {
    guard types.contains(node.type) else { return nil }
    let point = try DocumentModel.resolve(document, position)
    for depth in (0...point.depth).reversed() {
      let parent = point.node(depth)
      if DocumentModel.isTextBlock(parent) { continue }
      let after = depth < point.depth && position > (point.start(depth+1) + point.end(depth+1)) / 2
      let index = point.index(depth) + (after ? 1 : 0)
      var content = parent.children
      content.insert(node, at: index)
      if (try? DocumentModel.close(parent, content: content)) != nil {
        if depth == point.depth { return position }
        return after ? point.after(depth+1) : point.before(depth+1)
      }
    }
    return nil
  }

  /// Reuse the exact node and its file reference. Publish the document only
  /// once both edits validate, even when leaving a required table cell empty.
  public static func move(_ document: JSONValue, path: [Int], to position: Int) throws
    -> (document: JSONValue, path: [Int])? {
    let node = document.node(at: path)
    guard let target = try dropPosition(in: document, node: node, at: position) else { return nil }
    let source = try range(in: document, path: path)
    guard target < source.lowerBound || target > source.upperBound else { return nil }
    // Removing the last child of a quote removes that quote. A table
    // cell is isolating and must retain a valid empty paragraph instead.
    let deletion = try DocumentModel.deleteRange(document, from: source.lowerBound, to: source.upperBound)
    let removed = deletion.document
    let delta = DocumentModel.contentSize(removed) - DocumentModel.contentSize(document)
    let insertion = target > source.lowerBound ? max(deletion.caret, target + delta) : min(deletion.caret, target)
    let destination = try DocumentModel.resolve(removed, insertion)
    let newPath = destination.frames.map(\.index)
    let result = try DocumentModel.replace(removed, from: insertion, to: insertion,
      with: DocumentSlice(content: [node]))
    guard result != document, result.node(at: newPath) == node else { return nil }
    return (result, newPath)
  }

  static func titleWithPDFWidth(_ original: String, width: Int) -> String {
    let title = original.replacingOccurrences(of: #"(?i)\s*\[kangaroo-pdf-width=\d+\]\s*"#,
      with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    let tag = "[kangaroo-pdf-width=\(width)]"
    return title.isEmpty ? tag : title + " " + tag
  }
  public static func resize(_ document: JSONValue, path: [Int], width: Int) throws -> JSONValue {
    guard types.contains(document.node(at: path).type) else { throw BundleFailure("此节点不支持调整宽度。") }
    _ = try range(in: document, path: path)
    var node = document.node(at: path)
    var result = document
    node["attrs"]["width"] = .number(
      Decimal(node.type == "image" ? max(80, width) : max(260, min(1600, width))))
    if node.type == "kangarooPdf" {
      node["attrs"]["title"] = .string(titleWithPDFWidth(node["attrs"]["title"].string, width: node["attrs"]["width"].int))
    }
    // The existing image editor stores the width and lets the image retain its natural ratio.
    if node.type == "image" { node["attrs"]["height"] = .null }
    result.replace(at: path, with: node)
    return result
  }
}
