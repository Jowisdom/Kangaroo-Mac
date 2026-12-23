import Foundation
import NativeHTML

struct HTMLNode {
  var tag: String
  var attributes: [String: String]
  var text: String
  var children: [HTMLNode]
  subscript(_ attribute: String) -> String { attributes[attribute] ?? "" }
  var allText: String { tag == "#text" ? text : children.map(\.allText).joined() }
  static func parse(_ html: String) throws -> HTMLNode {
    let bytes = Array(html.utf8)
    guard bytes.count <= 32 * 1024 * 1024 else { throw BundleFailure("剪贴板 HTML 超过 32 MB，请分段粘贴。") }
    let document = bytes.withUnsafeBytes { buffer in
      kh_parse(buffer.baseAddress?.assumingMemoryBound(to: CChar.self), buffer.count)
    }
    guard let document else { throw BundleFailure("无法解析剪贴板 HTML。") }
    defer { kh_free_document(document) }
    var count = 0
    func read(_ pointer: UnsafeMutableRawPointer, depth: Int) throws -> HTMLNode? {
      count += 1
      guard depth < 256, count <= 200_000 else { throw BundleFailure("剪贴板 HTML 结构过于复杂。") }
      let type = kh_type(pointer)
      if type == 3 || type == 4 {
        return HTMLNode(
          tag: "#text", attributes: [:], text: kh_text(pointer).map { String(cString: $0) } ?? "",
          children: [])
      }
      guard type == 1 else { return nil }
      var attrs: [String: String] = [:]
      var children: [HTMLNode] = []
      var attr = kh_first_attribute(pointer)
      while let current = attr {
        if let name = kh_attribute_name(current), let value = kh_attribute_value(document, current)
        {
          attrs[String(cString: name).lowercased()] = String(cString: value)
          kh_free_string(value)
        }
        attr = kh_next_attribute(current)
      }
      var child = kh_child(pointer)
      while let current = child {
        if let node = try read(current, depth: depth + 1) { children.append(node) }
        child = kh_next(current)
      }
      return HTMLNode(
        tag: kh_name(pointer).map { String(cString: $0).lowercased() } ?? "", attributes: attrs,
        text: "", children: children)
    }
    guard let root = kh_root(document), let node = try read(root, depth: 0) else {
      throw BundleFailure("剪贴板 HTML 没有正文。")
    }
    return node
  }
}
