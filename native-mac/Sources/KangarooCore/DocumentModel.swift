// Position/slice conventions adapted from prosemirror-model (MIT).
// Copyright (C) 2015-2017 Marijn Haverbeke and others. See ThirdParty/ProseMirror-LICENSE.
import Foundation

public struct DocumentSlice: Codable, Equatable {
  public var content: [JSONValue]
  public var openStart: Int
  public var openEnd: Int
  public init(content: [JSONValue], openStart: Int = 0, openEnd: Int = 0) {
    self.content = content
    self.openStart = openStart
    self.openEnd = openEnd
  }
  public var size: Int { DocumentModel.size(content) - openStart - openEnd }
}

public enum DocumentModel {
  public struct TextBlock {
    public let path: [Int]
    public let start: Int
    public let node: JSONValue
    public var length: Int { DocumentModel.contentSize(node) }
  }
  static let containers: Set<String> = [
    "doc", "paragraph", "heading", "codeBlock", "blockquote", "bulletList", "orderedList",
    "taskList", "listItem", "taskItem", "table", "tableRow", "tableCell", "tableHeader",
  ]
  public static func isTextBlock(_ node: JSONValue) -> Bool {
    ["paragraph", "heading", "codeBlock"].contains(node.type)
  }
  static func isLeaf(_ node: JSONValue) -> Bool { !containers.contains(node.type) }
  public static func isInline(_ node: JSONValue) -> Bool {
    ["text", "hardBreak", "kangarooInlineMath"].contains(node.type)
  }
  static func isBlock(_ node: JSONValue) -> Bool {
    !isInline(node)
      && !["doc", "listItem", "taskItem", "tableRow", "tableCell", "tableHeader"].contains(
        node.type)
  }
  public static func nodeSize(_ node: JSONValue) -> Int {
    if node.type == "text" { return (node["text"].string as NSString).length }
    return isLeaf(node) ? 1 : contentSize(node) + 2
  }
  public static func contentSize(_ node: JSONValue) -> Int { size(node.children) }
  static func size(_ nodes: [JSONValue]) -> Int { nodes.reduce(0) { $0 + nodeSize($1) } }

  static func substring(_ value: String, from: Int, to: Int) throws -> String {
    let units = Array(value.utf16)
    guard from >= 0, to >= from, to <= units.count else { throw BundleFailure("文本选区越界。") }
    for offset in [from, to] where offset > 0 && offset < units.count {
      if (0xDC00...0xDFFF).contains(units[offset]) && (0xD800...0xDBFF).contains(units[offset - 1])
      {
        throw BundleFailure("选区不能切开 Unicode 字符。")
      }
    }
    return (value as NSString).substring(with: NSRange(location: from, length: to - from))
  }
  static func copy(_ node: JSONValue, content: [JSONValue]) -> JSONValue {
    var result = node
    result["content"] = .array(content)
    return result
  }
  static func append(_ child: JSONValue, to result: inout [JSONValue]) {
    if child.type == "text", child["text"].string.isEmpty { return }
    if child.type == "text", var previous = result.last, previous.type == "text" {
      var a = previous
      var b = child
      a["text"] = .string("")
      b["text"] = .string("")
      if a == b {
        previous["text"] = .string(previous["text"].string + child["text"].string)
        result[result.count - 1] = previous
        return
      }
    }
    result.append(child)
  }
  static func cut(_ content: [JSONValue], from: Int, to: Int) throws -> [JSONValue] {
    guard from >= 0, to >= from, to <= size(content) else { throw BundleFailure("文档片段越界。") }
    var offset = 0
    var result: [JSONValue] = []
    for child in content {
      let end = offset + nodeSize(child)
      if end > from && offset < to {
        var node = child
        if offset < from || end > to {
          if child.type == "text" {
            node["text"] = .string(
              try substring(
                child["text"].string, from: max(0, from - offset),
                to: min(nodeSize(child), to - offset)))
          } else if !isLeaf(child) {
            node = copy(
              child,
              content: try cut(
                child.children, from: max(0, from - offset - 1),
                to: min(contentSize(child), to - offset - 1)))
          }
        }
        append(node, to: &result)
      }
      offset = end
    }
    return result
  }

  struct Resolved {
    struct Frame {
      let node: JSONValue
      let index: Int
      let start: Int
      let childOffset: Int
    }
    let position: Int
    let frames: [Frame]
    let parentOffset: Int
    var depth: Int { frames.count - 1 }
    var textOffset: Int { parentOffset - frames.last!.childOffset }
    func node(_ depth: Int) -> JSONValue { frames[depth].node }
    func index(_ depth: Int) -> Int { frames[depth].index }
    func start(_ depth: Int) -> Int { frames[depth].start }
  }
  static func resolve(_ document: JSONValue, _ position: Int) throws -> Resolved {
    guard position >= 0, position <= contentSize(document) else { throw BundleFailure("文档位置越界。") }
    var node = document
    var parentOffset = position
    var start = 0
    var frames: [Resolved.Frame] = []
    while true {
      var index = 0
      var offset = 0
      while index < node.children.count && offset + nodeSize(node.children[index]) <= parentOffset {
        offset += nodeSize(node.children[index])
        index += 1
      }
      frames.append(.init(node: node, index: index, start: start, childOffset: offset))
      let remainder = parentOffset - offset
      if remainder == 0 { break }
      guard node.children.indices.contains(index) else { throw BundleFailure("无效的文档位置。") }
      node = node.children[index]
      if node.type == "text" {
        _ = try substring(node["text"].string, from: 0, to: remainder)
        break
      }
      guard !isLeaf(node) else { throw BundleFailure("选区不能切开内嵌节点。") }
      parentOffset = remainder - 1
      start += offset + 1
    }
    return Resolved(position: position, frames: frames, parentOffset: parentOffset)
  }

  public static func position(in document: JSONValue, path: [Int], offset: Int) throws -> Int {
    var node = document
    var start = 0
    for index in path {
      guard node.children.indices.contains(index) else { throw BundleFailure("选区节点不存在。") }
      start += size(Array(node.children.prefix(index))) + 1
      node = node.children[index]
    }
    guard offset >= 0, offset <= contentSize(node) else { throw BundleFailure("选区偏移越界。") }
    _ = try resolve(document, start + offset)
    return start + offset
  }
  public static func textBlocks(in document: JSONValue) -> [TextBlock] {
    var result: [TextBlock] = []
    func walk(_ node: JSONValue, path: [Int], start: Int) {
      if isTextBlock(node) {
        result.append(.init(path: path, start: start, node: node))
        return
      }
      var offset = start
      for (index, child) in node.children.enumerated() {
        walk(child, path: path + [index], start: offset + 1)
        offset += nodeSize(child)
      }
    }
    walk(document, path: [], start: 0)
    return result
  }
  public static func slice(_ document: JSONValue, from: Int, to: Int) throws -> DocumentSlice {
    guard to >= from else { throw BundleFailure("选区方向无效。") }
    let a = try resolve(document, from)
    let b = try resolve(document, to)
    if from == to { return DocumentSlice(content: []) }
    var depth = a.depth
    while depth > 0 && !(a.start(depth) <= to && a.start(depth) + contentSize(a.node(depth)) >= to)
    { depth -= 1 }
    let content = try cut(
      a.node(depth).children, from: from - a.start(depth), to: to - a.start(depth))
    return DocumentSlice(content: content, openStart: a.depth - depth, openEnd: b.depth - depth)
  }
  public static func plainText(_ nodes: [JSONValue], separator: String? = nil) -> String {
    nodes.map { node in
      switch node.type {
      case "text": return node["text"].string
      case "hardBreak": return "\n"
      case "kangarooInlineMath", "kangarooBlockMath": return node["attrs"]["latex"].string
      case "image": return node["attrs"]["alt"].string
      case "kangarooAttachment", "kangarooPdf", "kangarooVideo":
        return node["attrs"]["label"].string
      default: return plainText(node.children, separator: isTextBlock(node) ? "" : "\n")
      }
    }.joined(separator: separator ?? (nodes.allSatisfy(isInline) ? "" : "\n"))
  }

  static func close(_ node: JSONValue, content: [JSONValue]) throws -> JSONValue {
    let valid: Bool
    switch node.type {
    case "doc", "blockquote", "tableCell", "tableHeader":
      valid = !content.isEmpty && content.allSatisfy(isBlock)
    case "paragraph", "heading": valid = content.allSatisfy(isInline)
    case "codeBlock": valid = content.allSatisfy { $0.type == "text" && $0["marks"].array.isEmpty }
    case "bulletList", "orderedList":
      valid = !content.isEmpty && content.allSatisfy { $0.type == "listItem" }
    case "taskList": valid = !content.isEmpty && content.allSatisfy { $0.type == "taskItem" }
    case "listItem", "taskItem":
      valid = content.first?.type == "paragraph" && content.allSatisfy(isBlock)
    case "table": valid = !content.isEmpty && content.allSatisfy { $0.type == "tableRow" }
    case "tableRow": valid = content.allSatisfy { ["tableCell", "tableHeader"].contains($0.type) }
    default: valid = false
    }
    guard valid else { throw BundleFailure("此替换会破坏 \(node.type) 的文档结构。") }
    let result = copy(node, content: content)
    if node.type == "table" { _ = try TableGrid(result) }
    return result
  }
}
