// Structural replacement adapted from prosemirror-model (MIT).
// Copyright (C) 2015-2017 Marijn Haverbeke and others. See ThirdParty/ProseMirror-LICENSE.
import Foundation

extension DocumentModel {
  public static func replace(_ document: JSONValue, from: Int, to: Int, with slice: DocumentSlice)
    throws -> JSONValue
  {
    guard from <= to, slice.openStart >= 0, slice.openEnd >= 0, slice.size >= 0 else {
      throw BundleFailure("文档替换范围无效。")
    }
    let a = try resolve(document, from)
    let b = try resolve(document, to)
    guard slice.openStart <= a.depth, a.depth - slice.openStart == b.depth - slice.openEnd else {
      throw BundleFailure("选区两端的容器深度无法直接拼接。")
    }
    let result = try replaceOuter(a, b, slice: slice, depth: 0)
    try validate(result)
    return result
  }

  public static func validate(_ node: JSONValue) throws {
    if !isLeaf(node) {
      _ = try close(node, content: node.children)
      for child in node.children { try validate(child) }
    } else if node.type == "text" && node["text"].string.isEmpty {
      throw BundleFailure("文档包含空文本节点。")
    }
  }

  public static func replaceText(
    _ document: JSONValue, from: Int, to: Int, text: String, marks: [JSONValue] = []
  ) throws -> JSONValue {
    try replaceTextEdit(document, from: from, to: to, text: text, marks: marks).document
  }

  public static func replaceTextEdit(
    _ document: JSONValue, from: Int, to: Int, text: String, marks: [JSONValue] = []
  ) throws -> FittedDocumentEdit {
    let a = try resolve(document, from)
    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
      of: "\r", with: "\n")
    func run(_ value: String) -> [JSONValue] {
      guard !value.isEmpty else { return [] }
      var node = JSONValue.text(value)
      if !marks.isEmpty && a.node(a.depth).type != "codeBlock" { node["marks"] = .array(marks) }
      return [node]
    }
    let slice: DocumentSlice
    if from == 0 && to == contentSize(document) {
      slice = DocumentSlice(
        content: normalized.components(separatedBy: "\n").map { value in
          var paragraph = JSONValue.paragraph()
          paragraph["content"] = .array(run(value))
          return paragraph
        })
    } else if a.node(a.depth).type == "codeBlock" || !normalized.contains("\n") {
      slice = DocumentSlice(content: run(normalized))
    } else {
      slice = DocumentSlice(
        content: normalized.components(separatedBy: "\n").map { value in
          var paragraph = JSONValue.paragraph()
          paragraph["content"] = .array(run(value))
          return paragraph
        }, openStart: 1, openEnd: 1)
    }
    return try replaceRange(document, from: from, to: to, with: slice)
  }

  private static func replaceOuter(
    _ from: Resolved, _ to: Resolved, slice: DocumentSlice, depth: Int
  ) throws -> JSONValue {
    let index = from.index(depth)
    let node = from.node(depth)
    if index == to.index(depth) && depth < from.depth - slice.openStart {
      var children = node.children
      children[index] = try replaceOuter(from, to, slice: slice, depth: depth + 1)
      return copy(node, content: children)
    }
    if slice.content.isEmpty {
      return try close(node, content: replaceTwoWay(from, to, depth: depth))
    }
    if slice.openStart == 0 && slice.openEnd == 0 && from.depth == depth && to.depth == depth {
      var content = try cut(node.children, from: 0, to: from.parentOffset)
      for child in slice.content { append(child, to: &content) }
      for child in try cut(node.children, from: to.parentOffset, to: contentSize(node)) {
        append(child, to: &content)
      }
      return try close(node, content: content)
    }
    let (start, end) = try prepareSlice(slice, along: from)
    return try close(node, content: replaceThreeWay(from, start, end, to, depth: depth))
  }
  private static func join(_ main: JSONValue, _ other: JSONValue) throws -> JSONValue {
    let blocks: Set<String> = [
      "doc", "blockquote", "listItem", "taskItem", "tableCell", "tableHeader",
    ]
    let lists: Set<String> = ["bulletList", "orderedList"]
    guard
      main.type == other.type || (isTextBlock(main) && isTextBlock(other))
        || (blocks.contains(main.type) && blocks.contains(other.type))
        || (lists.contains(main.type) && lists.contains(other.type))
    else {
      throw BundleFailure("不能直接拼接 \(main.type) 和 \(other.type)。")
    }
    return main
  }
  private static func addRange(
    _ start: Resolved?, _ end: Resolved?, depth: Int, into result: inout [JSONValue]
  ) throws {
    let node = (end ?? start)!.node(depth)
    var first = 0
    let last = end?.index(depth) ?? node.children.count
    if let start {
      first = start.index(depth)
      if start.depth > depth {
        first += 1
      } else if start.textOffset > 0 {
        var after = node.children[first]
        after["text"] = .string(
          try substring(after["text"].string, from: start.textOffset, to: nodeSize(after)))
        append(after, to: &result)
        first += 1
      }
    }
    if first < last { for index in first..<last { append(node.children[index], to: &result) } }
    if let end, end.depth == depth && end.textOffset > 0 {
      var before = node.children[end.index(depth)]
      before["text"] = .string(try substring(before["text"].string, from: 0, to: end.textOffset))
      append(before, to: &result)
    }
  }
  private static func replaceTwoWay(_ from: Resolved, _ to: Resolved, depth: Int) throws
    -> [JSONValue]
  {
    var content: [JSONValue] = []
    try addRange(nil, from, depth: depth, into: &content)
    if from.depth > depth {
      let node = try join(from.node(depth + 1), to.node(depth + 1))
      append(try close(node, content: replaceTwoWay(from, to, depth: depth + 1)), to: &content)
    }
    try addRange(to, nil, depth: depth, into: &content)
    return content
  }
  private static func replaceThreeWay(
    _ from: Resolved, _ start: Resolved, _ end: Resolved, _ to: Resolved, depth: Int
  ) throws -> [JSONValue] {
    let openStart = from.depth > depth ? try join(from.node(depth + 1), start.node(depth + 1)) : nil
    let openEnd = to.depth > depth ? try join(end.node(depth + 1), to.node(depth + 1)) : nil
    var content: [JSONValue] = []
    try addRange(nil, from, depth: depth, into: &content)
    if let openStart, let openEnd, start.index(depth) == end.index(depth) {
      _ = try join(openStart, openEnd)
      append(
        try close(openStart, content: replaceThreeWay(from, start, end, to, depth: depth + 1)),
        to: &content)
    } else {
      if let openStart {
        append(
          try close(openStart, content: replaceTwoWay(from, start, depth: depth + 1)), to: &content)
      }
      try addRange(start, end, depth: depth, into: &content)
      if let openEnd {
        append(try close(openEnd, content: replaceTwoWay(end, to, depth: depth + 1)), to: &content)
      }
    }
    try addRange(to, nil, depth: depth, into: &content)
    return content
  }
  private static func prepareSlice(_ slice: DocumentSlice, along position: Resolved) throws -> (
    Resolved, Resolved
  ) {
    let extra = position.depth - slice.openStart
    var node = copy(position.node(extra), content: slice.content)
    if extra > 0 {
      for depth in (0..<extra).reversed() { node = copy(position.node(depth), content: [node]) }
    }
    return (
      try resolve(node, slice.openStart + extra),
      try resolve(node, contentSize(node) - slice.openEnd - extra)
    )
  }
}
