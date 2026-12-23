import AppKit
import KangarooCore

extension RichText {
  static func importRTF(_ text: NSAttributedString) throws -> DocumentSlice {
    var paragraphs: [[JSONValue]] = [[]]
    var hasAttachment = false
    text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attrs, range, _ in
      if attrs[.attachment] != nil {
        hasAttachment = true
        return
      }
      var marks: [JSONValue] = []
      func mark(_ name: String, attrs: [String: JSONValue] = [:]) {
        var node: JSONValue = .object(["type": .string(name)])
        if !attrs.isEmpty { node["attrs"] = .object(attrs) }
        marks.append(node)
      }
      if let font = attrs[.font] as? NSFont {
        let traits = NSFontManager.shared.traits(of: font)
        if traits.contains(.boldFontMask) { mark("bold") }
        if traits.contains(.italicFontMask) { mark("italic") }
      }
      if (attrs[.underlineStyle] as? NSNumber)?.intValue ?? 0 > 0 { mark("underline") }
      if (attrs[.strikethroughStyle] as? NSNumber)?.intValue ?? 0 > 0 { mark("strike") }
      if let link = attrs[.link] {
        mark(
          "link",
          attrs: ["href": .string((link as? URL)?.absoluteString ?? String(describing: link))])
      }
      for (attribute, name) in [
        (NSAttributedString.Key.foregroundColor, "textColor"), (.backgroundColor, "textHighlight"),
      ] {
        if let color = (attrs[attribute] as? NSColor)?.usingColorSpace(.sRGB),
          color.alphaComponent > 0
        {
          let rgb = [color.redComponent, color.greenComponent, color.blueComponent].map {
            Int(($0 * 255).rounded())
          }
          if name == "textHighlight" || rgb != [0, 0, 0] {
            mark(
              name,
              attrs: ["color": .string(String(format: "#%02x%02x%02x", rgb[0], rgb[1], rgb[2]))])
          }
        }
      }
      let string = (text.string as NSString).substring(with: range).replacingOccurrences(
        of: "\r\n", with: "\n"
      ).replacingOccurrences(of: "\r", with: "\n")
      for (index, part) in string.components(separatedBy: "\n").enumerated() {
        if index > 0 { paragraphs.append([]) }
        if !part.isEmpty {
          var node = JSONValue.text(part)
          if !marks.isEmpty { node["marks"] = .array(marks) }
          paragraphs[paragraphs.count - 1].append(node)
        }
      }
    }
    guard !hasAttachment else { throw BundleFailure("这段内容含有图片附件，需要先导入附件文件。") }
    if paragraphs.count == 1 { return DocumentSlice(content: paragraphs[0]) }
    return DocumentSlice(
      content: paragraphs.map { .object(["type": .string("paragraph"), "content": .array($0)]) },
      openStart: 1, openEnd: 1)
  }
}

extension NativeApp {
  /// RTFD stores the bytes alongside the formatted runs. Only consume embedded
  /// files and directories, never resolve symbolic links supplied by a paste.
  func richPaste(_ pasteboard: NSPasteboard, session: Session) throws -> (
    slice: DocumentSlice, assets: [String: Data], directories: Set<String>
  )? {
    guard let data = pasteboard.data(forType: .rtfd),
      let text = NSAttributedString(rtfd: data, documentAttributes: nil),
      text.containsAttachments(in: NSRange(location: 0, length: text.length)) else {
      return try htmlPaste(pasteboard, session: session).map { ($0.slice, $0.assets, session.stagedDirectories) }
    }
    var tree = session.stagedTree
    var nodes = [JSONValue]()
    func appendText(_ range: NSRange) throws {
      guard range.length > 0 else { return }
      let slice = try RichText.importRTF(text.attributedSubstring(from: range))
      if slice.openStart > 0 { nodes.append(contentsOf: slice.content) }
      else if !slice.content.isEmpty {
        nodes.append(.object(["type": .string("paragraph"), "content": .array(slice.content)]))
      }
    }
    var cursor = 0
    while cursor < text.length {
      var range = NSRange()
      let value = text.attribute(.attachment, at: cursor, effectiveRange: &range)
      if let attachment = value as? NSTextAttachment {
        guard let file = attachment.fileWrapper else { throw BundleFailure("无法读取剪贴板中的嵌入文件。") }
        let name = ((file.preferredFilename ?? file.filename ?? "附件") as NSString).lastPathComponent
        let image = file.isRegularFile && AttachmentNames.isImageFilename(name) && file.regularFileContents.flatMap { NSImage(data: $0) } != nil
        let path = try AttachmentNames.unique(filename: name, root: session.store.resourceRoot,
          staged: tree.files, directories: tree.directories, image: image)
        var snapshot = AssetTree()
        func collect(_ wrapper: FileWrapper, at relative: String, depth: Int) throws {
          guard depth <= 128, !wrapper.isSymbolicLink else { throw BundleFailure("无法粘贴嵌套过深的目录或符号链接。") }
          if wrapper.isRegularFile, let data = wrapper.regularFileContents {
            snapshot.files[relative] = data
          } else if wrapper.isDirectory, let children = wrapper.fileWrappers {
            snapshot.directories.insert(relative)
            var names = Set<String>()
            for (key, child) in children {
              guard !key.isEmpty, ![".", ".."].contains(key), !key.contains("/"), !key.contains("\\"),
                names.insert(key.lowercased()).inserted else { throw BundleFailure("剪贴板中的附件名称无效。") }
              try collect(child, at: relative + "/" + key, depth: depth + 1)
            }
          } else { throw BundleFailure("无法读取剪贴板中的嵌入文件。") }
        }
        try collect(file, at: path, depth: 0)
        try tree.merge(snapshot)
        for _ in 0..<range.length {
          let item = ImportedAsset(name: name, path: path, directory: file.isDirectory, image: image)
          nodes.append(try importedNode(item, assets: tree, session: session))
        }
      } else {
        try appendText(range)
      }
      cursor = NSMaxRange(range)
    }
    return (DocumentSlice(content: nodes, openStart: nodes.first?.type == "paragraph" ? 1 : 0,
      openEnd: nodes.last?.type == "paragraph" ? 1 : 0), tree.files, tree.directories)
  }
}
