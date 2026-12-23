import AppKit

// Vector artwork from the macOS v3.0 editing toolbar. AppKit draws it as a template image.
enum EditorToolArtwork {
  private static let shapes: [String: String] = [
    "undo": #"<path d="M3 10h10a7 7 0 0 1 0 14" transform="translate(0 -5)"/><path d="m7 1-4 4 4 4"/>"#,
    "redo": #"<path d="M21 5H11a7 7 0 0 0 0 14"/><path d="m17 1 4 4-4 4"/>"#,
    "heading": #"<path d="M3 5h12M9 5v14M6 19h6M17 12h4M17 16h4M17 20h4"/>"#,
    "bulletList": #"<path d="M9 6h12M9 12h12M9 18h12"/><circle cx="4" cy="6" r=".6"/><circle cx="4" cy="12" r=".6"/><circle cx="4" cy="18" r=".6"/>"#,
    "orderedList": #"<path d="M10 6h11M10 12h11M10 18h11M3 3h1v6M2 9h4M2 14c0-3 4-3 4 0 0 2-4 3-4 6h4"/>"#,
    "blockquote": #"<path d="M9 5H3v7h6v-7Zm12 0h-6v7h6v-7ZM9 12c0 4-2 6-5 7M21 12c0 4-2 6-5 7"/>"#,
    "taskList": #"<rect x="3" y="3" width="18" height="18" rx="3"/><path d="m7 12 3 3 7-7"/>"#,
    "textHighlight": #"<path d="m9 15 7-11 5 4-8 10-4-3ZM9 15l-4 4 4 1 4-2M3 22h9"/>"#,
    "table": #"<rect x="3" y="3" width="18" height="18" rx="2"/><path d="M3 9h18M9 3v18M3 15h18M15 9v12"/>"#,
    "link": #"<path d="m10 13 4-4M8 16l-1 1a4 4 0 0 1-6-6l4-4a4 4 0 0 1 6 0M13 17a4 4 0 0 0 6 0l4-4a4 4 0 0 0-6-6l-1 1" transform="translate(0 -1)"/>"#,
    "inline-math": #"<path d="m2 13 4 4 4-13h12M14 11l7 8M21 11l-7 8"/>"#,
    "block-math": #"<path d="M20 4H5l8 8-8 8h15"/>"#,
    "codeBlock": #"<path d="m4 6 6 6-6 6M13 18h7"/>"#,
    "insert-date": #"<rect x="3" y="5" width="18" height="16" rx="2"/><path d="M7 3v4M17 3v4M3 11h18M7 15h2M13 15h2"/>"#,
  ]

  static func image(for key: String) -> NSImage? {
    let size = NSSize(width: 16, height: 16)
    let icon: NSImage?
    if let shape = shapes[key] {
      let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="black" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">"# + shape + "</svg>"
      icon = NSImage(data: Data(svg.utf8))
    } else if let letter = ["bold": "B", "underline": "U", "strike": "S", "textColor": "A"][key] {
      icon = NSImage(size: size, flipped: false) { _ in
        let font = NSFont(name: "Arial-BoldMT", size: key == "textColor" ? 16 : 15) ?? .boldSystemFont(ofSize: 15)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        if key == "underline" { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if key == "strike" { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        let text = NSAttributedString(string: letter, attributes: attrs)
        text.draw(at: NSPoint(x: (16 - text.size().width) / 2, y: (16 - text.size().height) / 2))
        return true
      }
    } else { return nil }
    icon?.isTemplate = true
    return icon
  }
}
