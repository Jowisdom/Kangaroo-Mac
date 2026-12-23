import Foundation
import KangarooCore

/// Previews are bounded excerpts. Equality, publication and validation always
/// use the original unabridged bytes. Large wholesale changes skip Myers diff.
struct ConflictPreview {
  struct Side {
    let text: String
    let highlights: [NSRange]
    let clipped: Bool
    let originalLines: [(NSRange, String)]

    // Only decode the native renderer's canonical local destinations, after
    // comparing the raw lines. Leave relative escaping and web URLs intact.
    private static let attachment = try! NSRegularExpression(pattern: #"\]\(<((?:attachments|assets)/[^<>\s]+)>\)"#)
    private static func readableLinks(_ line: String) -> String {
      guard line.contains("%"), line.contains("](<") else { return line }
      let value = NSMutableString(string: line)
      for match in attachment.matches(in: line, range: NSRange(location: 0, length: value.length)).reversed() {
        let range = match.range(at: 1)
        let raw = value.substring(with: range)
        guard let path = raw.removingPercentEncoding, path != raw,
          path.rangeOfCharacter(from: .controlCharacters) == nil,
          path.rangeOfCharacter(from: CharacterSet(charactersIn: "<>#?%")) == nil,
          DocumentAssets.encodedPath(path) == raw else { continue }
        value.replaceCharacters(in: range, with: path)
      }
      return value as String
    }

    init(_ lines: [Substring], changed: Set<Int>, anchor: Int, displayAttachmentNames: Bool) {
      let start = max(0, anchor - 35)
      var result = start > 0 ? "…\n" : ""
      var marks = [NSRange]()
      var originals = [(NSRange, String)]()
      var shortened = start > 0
      var offset = result.utf16.count
      for i in start..<lines.count {
        if i >= start + 800 || offset >= 64_000 {
          result += "…"
          shortened = true
          break
        }
        let line = lines[i].prefix(4096)
        let raw = String(line)
        let shown = displayAttachmentNames ? Self.readableLinks(raw) : raw
        result += shown
        let size = shown.utf16.count
        if shown != raw { originals.append((NSRange(location: offset, length: size), raw)) }
        if changed.contains(i) { marks.append(NSRange(location: offset, length: max(1, size))) }
        offset += size
        if line.endIndex != lines[i].endIndex {
          result += "…"
          shortened = true
          offset += 1
        }
        if i != lines.count - 1 { result += "\n"; offset += 1 }
      }
      text = result
      highlights = marks.filter { NSMaxRange($0) <= offset }
      clipped = shortened
      originalLines = originals
    }
  }

  let local: Side
  let remote: Side
  let identical: Bool
  let approximate: Bool

  init(_ left: String, _ right: String, displayAttachmentNames: Bool = false) {
    let a = left.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    let b = right.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    var prefix = 0, endA = a.count, endB = b.count
    while prefix < min(endA, endB), a[prefix] == b[prefix] { prefix += 1 }
    while endA > prefix && endB > prefix && a[endA - 1] == b[endB - 1] { endA -= 1; endB -= 1 }
    identical = prefix == a.count && prefix == b.count
    approximate = max(endA, endB) - prefix > 1200
    var removed = Set<Int>(), added = Set<Int>()
    if approximate {
      removed.formUnion(prefix..<min(endA, prefix + 800))
      added.formUnion(prefix..<min(endB, prefix + 800))
    } else if !identical {
      for change in b[prefix..<endB].difference(from: a[prefix..<endA]) {
        switch change {
        case .remove(let i, _, _): removed.insert(prefix + i)
        case .insert(let i, _, _): added.insert(prefix + i)
        }
      }
    }
    let anchor = identical ? 0 : prefix
    local = Side(a, changed: removed, anchor: anchor, displayAttachmentNames: displayAttachmentNames)
    remote = Side(b, changed: added, anchor: anchor, displayAttachmentNames: displayAttachmentNames)
  }
}
