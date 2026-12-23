import AppKit
import UniformTypeIdentifiers
import KangarooCore

extension NSPasteboard {
  // Inspect type names only during menu validation. Prefer lossless formats
  // when a screenshot or browser supplies multiple representations.
  var editorImageType: PasteboardType? {
    availableType(from: [.png, .tiff]) ?? types?.first {
      UTType($0.rawValue)?.conforms(to: .image) == true
    }
  }

  // All in-app copy and paste actions share the same board. Automated windows
  // never overwrite or inspect the Mac user's clipboard.
  static let editorClipboard: NSPasteboard = NativeRuntime.checking
    ? NSPasteboard.withUniqueName() : .general
}

struct RichClipboard: Codable {
  let version: Int
  let sourceBundle: String
  let slice: DocumentSlice
  let isCut: Bool?
  let assets: [String: Data]?
  var directories: Set<String>? = nil
  var snapshotOnlyPaths: Set<String>? = nil

  static func capture(_ slice: DocumentSlice, session: Session, cut: Bool) throws
    -> (payload: RichClipboard, snapshot: AssetTree) {
    let staged = session.stagedTree
    let snapshot = try DocumentAssets.captureTree(slice.content, root: session.store.resourceRoot, staged: staged)
    // A draft's entire bundle goes away on first save or discard. For saved
    // documents only staged files can legitimately disappear with the session.
    let transient = session.isUntitled ? snapshot : staged
    let payload = RichClipboard(
      version: 1, sourceBundle: session.store.url.path, slice: slice, isCut: cut,
      assets: snapshot.files, directories: snapshot.directories,
      snapshotOnlyPaths: Set(transient.files.keys).union(transient.directories))
    return (payload, snapshot)
  }

  // The original Mac app resolves each media URL from this accompanying source map.
  func v3Data() throws -> Data {
    var images = [String: JSONValue](), links = [String: JSONValue](), attachments = [String: JSONValue]()
    let root = URL(fileURLWithPath: sourceBundle)
    func file(_ reference: String) -> JSONValue? {
      guard let path = try? DocumentAssets.relativePath(reference) else { return nil }
      return .string(root.appendingPathComponent(path).path)
    }
    func walk(_ node: JSONValue) {
      let attrs = node["attrs"]
      if node.type == "image" {
        let src = attrs["src"].string
        if !src.isEmpty { images[src] = file(src) ?? .string(src) }
      } else if ["kangarooPdf", "kangarooVideo", "kangarooAttachment"].contains(node.type) {
        let href = attrs["href"].string
        if let path = file(href) {
          attachments[href] = .object(["absolutePath": path, "label": attrs["label"],
            "title": attrs["title"], "width": attrs["width"],
            "nodeType": .string(node.type == "kangarooPdf" ? node.type : "kangarooAttachment")])
        }
      }
      for mark in node["marks"].array where mark.type == "link" {
        let href = mark["attrs"]["href"].string
        if let path = file(href) { links[href] = path }
      }
      node.children.forEach(walk)
    }
    slice.content.forEach(walk)
    var fragment: JSONValue = .object(["content": .array(slice.content)])
    if slice.openStart != 0 { fragment["openStart"] = .number(Decimal(slice.openStart)) }
    if slice.openEnd != 0 { fragment["openEnd"] = .number(Decimal(slice.openEnd)) }
    return try JSONValue.object(["operation": .string(isCut == true ? "cut" : "copy"),
      "bundlePath": .string(sourceBundle), "slice": fragment, "images": .object(images),
      "links": .object(links), "attachments": .object(attachments)]).encoded()
  }

}

extension NativeApp {
  static let richClipboardType = NSPasteboard.PasteboardType("com.wisdom.kangaroo.document-slice")

  @discardableResult func copyDocumentSelection(
    to pasteboard: NSPasteboard = .editorClipboard, cut: Bool = false
  ) -> Bool {
    if selectedTableCells != nil { return copyTableSelection(to: pasteboard, cut: cut) }
    guard let session = current, let range = activeDocumentRange(), range.from != range.to else {
      return false
    }
    do {
      let slice = try DocumentModel.slice(session.document, from: range.from, to: range.to)
      try writeDocumentSlice(slice, session: session, to: pasteboard, cut: cut)
      if cut, session.store.warning == nil {
        if selectedMediaPath != nil {
          deleteMedia()
          return true
        }
        applyDocumentSelection(range)
        return replaceDocumentSelection(with: "")
      }
      return true
    } catch {
      show(error)
      return true
    }
  }

  func writeDocumentSlice(_ slice: DocumentSlice, session: Session, to pasteboard: NSPasteboard,
    cut: Bool = false, cacheDirectory: URL? = nil) throws {
    let (payload, snapshot) = try RichClipboard.capture(slice, session: session, cut: cut)
    let data = try JSONEncoder().encode(payload)
    let v3Data = try payload.v3Data()
    let html = try? clipboardHTML(slice, session: session)
    let formula = slice.content.count == 1 && slice.content.first?.type == "kangarooBlockMath"
      ? slice.content.first.flatMap { (try? Markdown.render($0)).map { $0 + "\n" } } : nil
    // Publish one item with both a document slice and a Finder file representation.
    // A cut transfers the reference only, never the underlying file.
    var filename: String?
    if !cut, slice.content.count == 1, let node = slice.content.first, MediaEditing.types.contains(node.type),
      let path = try DocumentAssets.relativePath(node["attrs"][node.type == "image" ? "src" : "href"].string)
    {
      let url = try existingAttachment(path, session: session)
      try writeFileClipboard(url, stagedPath: path, session: session, pasteboard: pasteboard,
        cacheDirectory: cacheDirectory, captured: snapshot)
      filename = url.lastPathComponent
      if node.type == "image", let bytes = snapshot.files[path] {
        if bytes.starts(with: [137,80,78,71,13,10,26,10]) {
          pasteboard.setData(bytes, forType: .png)
        } else if let tiff = NSImage(data: bytes)?.tiffRepresentation {
          pasteboard.setData(tiff, forType: .tiff)
        }
      }
    } else {
      pasteboard.clearContents()
    }
    pasteboard.setData(data, forType: Self.richClipboardType)
    pasteboard.setData(v3Data, forType: Self.v3SliceType)
    if let html { pasteboard.setString(html, forType: .html) }
    pasteboard.setString(filename ?? formula ?? DocumentModel.plainText(slice.content), forType: .string)
    let inline = slice.content.allSatisfy(DocumentModel.isInline)
    let fragment = JSONValue.object(["type": .string(inline ? "paragraph" : "doc"), "content": .array(slice.content)])
    if let markdown = try? Markdown.render(fragment) {
      pasteboard.setString(markdown, forType: .init("text/markdown"))
      pasteboard.setString(markdown, forType: .init("net.daringfireball.markdown"))
    }
    let attributed = NSMutableAttributedString(string: "")
    func append(_ nodes: [JSONValue]) {
      for (index, node) in nodes.enumerated() {
        if DocumentModel.isTextBlock(node) {
          attributed.append(RichText.decode(node))
        } else if node.type == "text" || node.type == "hardBreak"
          || node.type == "kangarooInlineMath"
        {
          attributed.append(
            RichText.decode(.object(["type": .string("paragraph"), "content": .array([node])])))
        } else if !node.children.isEmpty {
          append(node.children)
        } else {
          attributed.append(NSAttributedString(string: DocumentModel.plainText([node])))
        }
        if index < nodes.count - 1
          && !["text", "hardBreak", "kangarooInlineMath"].contains(node.type)
        {
          attributed.append(NSAttributedString(string: "\n"))
        }
      }
    }
    if let text = filename ?? formula { attributed.append(NSAttributedString(string: text)) }
    else { append(slice.content) }
    if let rtf = attributed.rtf(
      from: NSRange(location: 0, length: attributed.length), documentAttributes: [:])
    {
      pasteboard.setData(rtf, forType: .rtf)
    }
  }

  // A single selected attachment is an insertion anchor. Text and multi-block
  // selections, formulas and horizontal rules keep normal replacement behavior.
  func documentPasteRange() -> DocumentSelection? {
    guard let range = activeDocumentRange() else { return nil }
    if documentSelection == nil, formulaGap == nil, let path = selectedMediaPath,
      let node = current?.document.node(at: path), MediaEditing.types.contains(node.type) {
      return DocumentSelection(anchor: range.to, head: range.to)
    }
    return range
  }

  // An existing path copied as text is a link. Finder's file URL pasteboard
  // type continues through the normal attachment importer.
  private func absolutePasteLink(_ text: String) -> JSONValue? {
    let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.contains(where: { $0.isNewline }), raw.utf8.count <= 8192 else { return nil }
    let path: String
    if raw.lowercased().hasPrefix("file:") {
      guard let url = URL(string: raw), url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost" else { return nil }
      path = url.path
    } else {
      let decoded = raw.removingPercentEncoding ?? raw
      guard decoded.hasPrefix("/") || decoded.hasPrefix("~/") else { return nil }
      path = (decoded as NSString).expandingTildeInPath
    }
    guard path.hasPrefix("/"), !path.contains("\0"), FileManager.default.fileExists(atPath: path) else { return nil }
    let url = URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL
    let source = EditableLinks.compose(label: url.path, href: url.absoluteString, encodedHref: true)
    return DocumentModel.settingMark(.text(source), name: "link",
      attributes: .object(["href": .string(url.absoluteString), "title": .null]))
  }

  @discardableResult func pasteDocument(from pasteboard: NSPasteboard = .editorClipboard) -> Bool {
    if pasteTableSelection(from: pasteboard) { return true }
    guard let session = current, session.store.warning == nil, let range = documentPasteRange()
    else { return false }
    do {
      var slice: DocumentSlice
      var assets = session.stagedAssets
      var directories = session.stagedDirectories
      if let payload = try clipboardPayload(pasteboard) {
        slice = payload.slice
        let transfer = try DocumentAssets.transplantTree(
          slice.content,
          snapshot: AssetTree(files: payload.assets ?? [:], directories: payload.directories ?? []),
          into: session.store.resourceRoot, staged: session.stagedTree,
          sameBundle: payload.sourceBundle == session.store.url.path)
        slice.content = transfer.nodes
        assets = transfer.staged.files
        directories = transfer.staged.directories
        var occupied = Set<String>()
        let identifiedTypes: Set<String> = [
          "taskItem", "image", "kangarooAttachment", "kangarooPdf", "kangarooVideo",
        ]
        func collectIDs(_ node: JSONValue, start: Int) {
          if identifiedTypes.contains(node.type),
            !(start >= range.from && start + DocumentModel.nodeSize(node) <= range.to)
          {
            occupied.insert(node.type + ":" + node["attrs"]["id"].string)
          }
          var offset = node.type == "doc" ? start : start + 1
          for child in node.children {
            collectIDs(child, start: offset)
            offset += DocumentModel.nodeSize(child)
          }
        }
        collectIDs(session.document, start: 0)
        func copyIdentity(_ node: JSONValue) -> JSONValue {
          var result = node
          if identifiedTypes.contains(node.type) {
            let id = node["attrs"]["id"].string
            let next =
              id.isEmpty || occupied.contains(node.type + ":" + id)
                || payload.sourceBundle != session.store.url.path
              ? UUID().uuidString.lowercased() : id
            result["attrs"]["id"] = .string(next)
            occupied.insert(node.type + ":" + next)
          }
          if case .array = node["content"] {
            result["content"] = .array(node.children.map(copyIdentity))
          }
          return result
        }
        slice.content = slice.content.map(copyIdentity)
      } else if pasteboard.editorImageType != nil,
        pasteboard.availableType(from: [.fileURL, .rtfd]) == nil,
        importPasteboardAssets(pasteboard, at: selectedMediaPath != nil && range.from == range.to ? range.to : nil) {
        // Browsers can include an HTML link and URL text alongside the bitmap.
        return true
      } else if documentSelection == nil, let path = focused?.nodePath,
        session.document.node(at: path).type == "codeBlock", let text = pasteboard.markdownPasteText {
        slice = try DocumentModel.plainPaste(text, in: session.document, at: range.from)
      } else if let text = pasteboard.markdownPasteText,
        pasteStructuredMarkdown(text, session: session, selection: range) {
        return true
      } else if let text = pasteboard.ordinaryPasteText, let link = absolutePasteLink(text),
        pasteboard.string(forType: .string) == text,
        session.document.node(at: focused?.nodePath ?? []).type != "codeBlock" {
        slice = DocumentSlice(content: [link])
      } else if let text = pasteboard.ordinaryPasteText {
        slice = try DocumentModel.plainPaste(text, in: session.document, at: range.from)
      } else if let imported = try richPaste(pasteboard, session: session) {
        slice = imported.slice
        assets = imported.assets
        directories = imported.directories
      } else if importPasteboardAssets(pasteboard, at: selectedMediaPath != nil && range.from == range.to ? range.to : nil) {
        return true
      } else if let data = pasteboard.data(forType: .rtf),
        let attributed = NSAttributedString(rtf: data, documentAttributes: nil)
      {
        slice = try RichText.importRTF(attributed)
      } else if let text = pasteboard.string(forType: .string) {
        slice = try DocumentModel.plainPaste(text, in: session.document, at: range.from)
      } else {
        return false
      }
      let all = range.from == 0 && range.to == DocumentModel.contentSize(session.document)
      let edit = try DocumentModel.replaceRange(
        session.document, from: range.from, to: range.to, with: slice)
      if !all, !slice.content.isEmpty, slice.content.allSatisfy({ $0.type == "text" || $0.type == "paragraph" }),
        completeImageInsertion(edit, session: session) { return true }
      let document = edit.document
      let end =
        all
        ? (DocumentModel.textBlocks(in: document).last.map { $0.start + $0.length } ?? 0)
        : edit.caret
      change(document, session: session, rerender: true, afterPosition: end, assets: assets, directories: directories)
      return true
    } catch {
      show(error)
      return true
    }
  }
}

extension NSPasteboard {
  private static let markdownTypes = [PasteboardType("text/markdown"),
    PasteboardType("net.daringfireball.markdown"), PasteboardType("public.markdown")]

  // Code editors often advertise highlighted RTF alongside the Markdown source.
  var markdownPasteText: String? {
    firstPasteText(Self.markdownTypes + [.string])
  }
  var ordinaryPasteText: String? {
    guard types?.contains(.rtf) != true else { return nil }
    return firstPasteText([.string] + Self.markdownTypes)
  }
  private func firstPasteText(_ candidates: [PasteboardType]) -> String? {
    guard let types, types.allSatisfy({ ![PasteboardType.fileURL, .png, .tiff, .rtfd].contains($0) }) else { return nil }
    for type in candidates {
      if types.contains(type), let text = string(forType: type), !text.isEmpty { return text }
    }
    return nil
  }
}
