import Foundation

extension HTMLNode {
  // libxml's HTML parser may strip the namespace prefix from Office tags.
  private var officeName: String { String(tag.split(separator: ":").last ?? "") }

  func officeContent() -> HTMLNode {
    var result = self
    switch officeName {
    case "omathpara", "omath":
      let latex = officeLatex()
      guard !latex.isEmpty else { return self }
      let block = officeName == "omathpara"
      result.tag = block ? "div" : "span"
      result.attributes["data-kangaroo-math"] = block ? "block" : "inline"
      result.attributes["data-latex"] = latex
      result.children = []
    case "imagedata" where !self["src"].isEmpty:
      result.tag = "img"
      result.attributes["alt"] = self["o:title"].isEmpty ? self["title"] : self["o:title"]
    default:
      if !children.isEmpty { result.children = children.map { $0.officeContent() } }
    }
    return result
  }

  private func officeLatex() -> String {
    func part(_ name: String) -> String {
      children.first { $0.officeName == name }?.officeLatex() ?? ""
    }
    func expression(_ name: String) -> String { "{" + part(name) + "}" }
    func property(_ key: String) -> String? {
      let settings = children.first { $0.officeName == officeName + "pr" }
      guard let item = settings?.children.first(where: { $0.officeName == key }) else { return nil }
      return item.attributes["m:val"] ?? item.attributes["val"]
    }
    func scripts() -> String {
      let lower = part("sub"), upper = part("sup")
      return (lower.isEmpty ? "" : "_{" + lower + "}") + (upper.isEmpty ? "" : "^{" + upper + "}")
    }
    switch officeName {
    case "#text": return text.trimmingCharacters(in: .whitespacesAndNewlines)
    case "t": return allText
    case "f": return "\\frac" + expression("num") + expression("den")
    case "rad":
      let degree = part("deg")
      return "\\sqrt" + (degree.isEmpty ? "" : "[" + degree + "]") + expression("e")
    case "ssup", "ssub", "ssubsup": return expression("e") + scripts()
    case "nary":
      let op = ["∑": "\\sum", "∏": "\\prod", "∫": "\\int", "∬": "\\iint", "∮": "\\oint"]
      let symbol = property("chr") ?? "∫"
      return (op[symbol] ?? symbol) + scripts() + expression("e")
    case "bar": return (property("pos") == "bot" ? "\\underline" : "\\overline") + expression("e")
    case "d":
      let open = property("begchr") ?? "(", close = property("endchr") ?? ")"
      let inner = children.filter { $0.officeName == "e" }.map { $0.officeLatex() }.joined(separator: property("sepchr") ?? "|")
      return (open == "{" ? "\\{" : open) + inner + (close == "}" ? "\\}" : close)
    case "m":
      let rows = children.filter { $0.officeName == "mr" }.map { row in
        row.children.filter { $0.officeName == "e" }.map { $0.officeLatex() }.joined(separator: " & ")
      }
      return "\\begin{matrix}" + rows.joined(separator: " \\\\ ") + "\\end{matrix}"
    default:
      if officeName.hasSuffix("pr") { return "" }
      return children.map { $0.officeLatex() }.joined()
    }
  }
}
