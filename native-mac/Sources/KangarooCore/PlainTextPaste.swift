import Foundation

extension DocumentModel {
  /// Mirror the editor's plain-text paste rule. Markdown headings and emphasis
  /// stay literal. Formula nodes, unlike surrounding text, receive no marks.
  public static func plainPaste(_ value: String, in document: JSONValue, at position: Int) throws -> DocumentSlice {
    let source = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    let point = try resolve(document, position)
    let parent = point.node(point.depth)
    if parent.type == "codeBlock" { return DocumentSlice(content: source.isEmpty ? [] : [.text(source)]) }
    let index = point.index(point.depth)
    let inside = point.textOffset > 0
    let run = inside || index == 0 ? index : index - 1
    var marks = [JSONValue]()
    if isTextBlock(parent), parent.children.indices.contains(run) {
      let next = index > 0 && index < parent.children.count ? parent.children[index]["marks"].array : []
      marks = parent.children[run]["marks"].array.filter { inside || $0.type != "link" || next.contains($0) }
    }
    func formula(_ latex: String, bracket: Bool, block: Bool) -> JSONValue {
      .object(["type": .string(block ? "kangarooBlockMath" : "kangarooInlineMath"),
        "attrs": .object(["latex": .string(latex), "delimiter": .string(bracket ? "bracket" : "dollar")])])
    }
    let whitespace = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}"))
    func inline(_ line: String) -> JSONValue {
      var nodes = [JSONValue]()
      let bytes = Array(line.utf8)
      var start = 0
      func append(to end: Int) {
        guard start < end else { return }
        var node = JSONValue.text(String(decoding: bytes[start..<end], as: UTF8.self))
        if !marks.isEmpty { node["marks"] = .array(marks) }
        nodes.append(node)
      }
      if MarkdownImport.isLiteralImage(line) {
        append(to: bytes.count)
        return .object(["type": .string("paragraph"), "content": .array(nodes)])
      }
      // Track each kind of closer independently so unmatched delimiters are linear.
      var slashes = 0, dollar: Int?, brackets = [Int]()
      var pairs = [Int: Int]()
      for i in bytes.indices {
        if slashes % 2 == 0 {
          if bytes[i] == 36 {
            if let previous = dollar { pairs[previous] = i }
            dollar = (i == 0 || bytes[i - 1] != 36) && (i + 1 == bytes.count || bytes[i + 1] != 36) ? i : nil
          } else if bytes[i] == 92, i + 1 < bytes.count {
            if bytes[i + 1] == 40 { brackets.append(i) }
            if bytes[i + 1] == 41 {
              for previous in brackets { pairs[previous] = i }
              brackets.removeAll(keepingCapacity: true)
            }
          }
        }
        slashes = bytes[i] == 92 ? slashes + 1 : 0
      }
      for i in bytes.indices where i >= start {
        guard let end = pairs[i] else { continue }
        let size = bytes[i] == 36 ? 1 : 2
        let latex = String(decoding: bytes[(i + size)..<end], as: UTF8.self)
        guard !latex.trimmingCharacters(in: whitespace).isEmpty else { continue }
        append(to: i)
        nodes.append(formula(latex, bracket: size == 2, block: false))
        start = end + size
      }
      append(to: bytes.count)
      var paragraph = JSONValue.paragraph()
      if !nodes.isEmpty { paragraph["content"] = .array(nodes) }
      return paragraph
    }
    let lines = source.components(separatedBy: "\n")
    let trimmed = lines.map { $0.trimmingCharacters(in: whitespace) }
    var blocks = [JSONValue]()
    var i = 0
    while i < lines.count {
      let line = trimmed[i]
      let bracket = line.hasPrefix("\\[")
      if bracket || line.hasPrefix("$$") {
        let close = bracket ? "\\]" : "$$"
        var latex = ""
        var end = i
        if line.count > 4 && line.hasSuffix(close) { latex = String(line.dropFirst(2).dropLast(2)) }
        else if line.count == 2, let j = trimmed[(i + 1)...].firstIndex(of: close) {
          end = j
          latex = lines[(i + 1)..<j].joined(separator: "\n")
        }
        latex = latex.trimmingCharacters(in: whitespace)
        if !latex.isEmpty {
          blocks.append(formula(latex, bracket: bracket, block: true))
          i = end + 1
          continue
        }
      }
      blocks.append(inline(lines[i]))
      i += 1
    }
    return DocumentSlice(content: blocks, openStart: blocks.first?.type == "paragraph" ? 1 : 0,
      openEnd: blocks.last?.type == "paragraph" ? 1 : 0)
  }
}
