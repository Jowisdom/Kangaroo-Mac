import Foundation

/// Clipboard-only recovery for Markdown copied through a rich-text editor.
/// Single-line image syntax is eligible too. The parsed URL is checked before insertion.
enum MarkdownPaste {
  private static let escapedBlock = try! NSRegularExpression(
    pattern: #"(?m)^ {0,3}(?:\\(?:#{1,6}[ \t]|>|[-+*][ \t]|\||(?:`\\){2}`)|[0-9]{1,9}\\\.[ \t])"#)

  static func source(_ text: String) -> String? {
    var source = text.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .newlines)
    let image = source.contains("![")
    guard image || source.contains("\n") else { return nil }
    let escaped = source.contains("\\") && escapedBlock.numberOfMatches(in: source,
      range: NSRange(source.startIndex..., in: source)) >= 2
      && source.range(of: #"(?m)^ {0,3}(?:`{3}|~{3})"#, options: .regularExpression) == nil
    if escaped { source = recoverEscapes(source) }
    guard image || source.range(of: #"(?m)^ {0,3}(?:#{1,6}[ \t]|>[ \t]|[-+*][ \t]|[0-9]{1,9}[.)][ \t]|`{3}|~{3}|\|[ \t]*:?-|:?-{3,}:?[ \t]*\|)"#,
      options: .regularExpression) != nil else { return nil }

    // Some clipboard producers wrap every source line in a paragraph, even
    // between a table header and delimiter. Never compact ordinary code blocks.
    if source.contains("\n\n"), !source.contains("\n\n\n"),
      source.range(of: #"[^\n]\n[^\n]"#, options: .regularExpression) == nil,
      escaped || source.range(of: #"\n\n {0,3}\|?[ \t]*:?-{3,}:?[ \t]*\|"#, options: .regularExpression) != nil {
      source = source.replacingOccurrences(of: "\n\n", with: "\n")
    }
    return source
  }

  private static func recoverEscapes(_ source: String) -> String {
    var inCode = false
    return source.components(separatedBy: "\n").map { line in
      var line = line
      if line.contains("&#"),
        let indent = line.range(of: #"(?i)^(?:[ \t]*&#(?:x20|32);)+"#, options: .regularExpression) {
        let spaces = line[indent].replacingOccurrences(of: #"(?i)&#(?:x20|32);"#, with: " ", options: .regularExpression)
        line.replaceSubrange(indent, with: spaces)
      }
      line = line.replacingOccurrences(of: #"\`"#, with: "`")
      if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inCode.toggle(); return line }
      guard !inCode else { return line }
      return line.replacingOccurrences(of: #"^([ \t]*)\\([#>|+-])"#, with: "$1$2", options: .regularExpression)
        .replacingOccurrences(of: #"\\([*~_#])"#, with: "$1", options: .regularExpression)
        .replacingOccurrences(of: #"^([ \t]*[0-9]{1,9})\\\."#, with: "$1.", options: .regularExpression)
    }.joined(separator: "\n")
  }
}
