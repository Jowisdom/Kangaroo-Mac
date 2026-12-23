import AppKit
import KangarooCore

struct NativeLinkContext {
  let range: DocumentSelection
  let label: String
  let href: String
  let source: String?
}

extension NativeApp {
  func linkContext() -> NativeLinkContext? {
    guard let session = current, selectedTableCells == nil, selectedMediaPath == nil,
      var range = activeDocumentRange()
    else { return nil }
    if let text = focused, documentSelection == nil,
      session.document.node(at: text.nodePath).type == "codeBlock"
    {
      return nil
    }
    var href = ""
    if documentSelection == nil, let text = focused {
      let node = session.document.node(at: text.nodePath)
      guard node.type != "codeBlock" else { return nil }
      var start =
        (try? DocumentModel.position(in: session.document, path: text.nodePath, offset: 0)) ?? 0
      let sourceRuns = EditableLinks.markedMatches(in: node.children).map {
        (start + $0.range.location, start + NSMaxRange($0.range), $0.parsed.href)
      }
      var runs: [(Int, Int, String)] = []
      for child in node.children {
        let end = start + DocumentModel.nodeSize(child)
        let link = child["marks"].array.first { $0.type == "link" }?["attrs"]["href"].string ?? ""
        if !link.isEmpty {
          if let last = runs.last, last.1 == start, last.2 == link {
            runs[runs.count - 1].1 = end
          } else {
            runs.append((start, end, link))
          }
        }
        start = end
      }
      if let run = sourceRuns.first(where: {
        $0.0 <= range.from && range.from < $0.1 && range.to <= $0.1
      })
        ?? sourceRuns.first(where: { range.from == range.to && $0.1 == range.from })
        ?? runs.first(where: { $0.0 <= range.from && range.from < $0.1 && range.to <= $0.1 })
        ?? runs.first(where: { range.from == range.to && $0.1 == range.from })
      {
        range = DocumentSelection(anchor: run.0, head: run.1)
        href = run.2
      }
    }
    guard let slice = try? DocumentModel.slice(session.document, from: range.from, to: range.to)
    else { return nil }
    if href.isEmpty {
      let nodes = selectedFormatNodes()
      let links = nodes.map {
        $0["marks"].array.first { $0.type == "link" }?["attrs"]["href"].string ?? ""
      }
      if let first = links.first, links.allSatisfy({ $0 == first }) { href = first }
    }
    let raw = DocumentModel.plainText(slice.content)
    let parsed = MarkdownLinkSource(raw)
    return NativeLinkContext(
      range: range, label: parsed?.displayLabel ?? raw, href: parsed?.href ?? href,
      source: parsed == nil ? nil : raw)
  }

  func prepareLinkTyping(_ text: BlockTextView) {
    let range = text.selectedRange()
    guard let source = text.typingAttributes[.sourceNode] as? Data,
      let node = try? JSONDecoder().decode(JSONValue.self, from: source),
      node["marks"].array.contains(where: { $0.type == "link" })
    else { return }
    func linkAt(_ offset: Int) -> JSONValue? {
      guard offset >= 0, offset < text.attributedString().length,
        let bytes = text.attributedString().attribute(.sourceNode, at: offset, effectiveRange: nil)
          as? Data,
        let value = try? JSONDecoder().decode(JSONValue.self, from: bytes)
      else { return nil }
      return value["marks"].array.first(where: { $0.type == "link" })
    }
    if range.length > 0 {
      guard NSMaxRange(range) <= text.attributedString().length,
        MarkdownLinkSource((text.string as NSString).substring(with: range)) != nil
      else { return }
    }
    let left = linkAt(range.location - 1)
    let right = linkAt(range.location)
    if range.length > 0 || left == nil || right == nil || left != right {
      text.typingAttributes = text.attributes(for: DocumentModel.settingMark(node, name: "link", attributes: nil))
    }
  }

  func normalizeChangedLinks(_ node: JSONValue, previous: JSONValue) -> JSONValue {
    guard node != previous else { return node }
    if node.type == "paragraph" || node.type == "heading" {
      return (try? EditableLinks.normalize(node, preserveLegacyLabels: true)) ?? node
    }
    guard node.type != "codeBlock", !node.children.isEmpty else { return node }
    // A split or join changes the index of every following block, but none
    // of the link text in that common suffix needs parsing again.
    var children = node.children
    let old = previous.children
    var end = children.count
    var oldEnd = old.count
    while end > 0, oldEnd > 0, children[end - 1] == old[oldEnd - 1] {
      end -= 1
      oldEnd -= 1
    }
    for index in 0..<end {
      let prior = old.indices.contains(index) ? old[index] : .null
      if children[index] != prior {
        children[index] = normalizeChangedLinks(children[index], previous: prior)
      }
    }
    var copy = node
    copy["content"] = .array(children)
    return copy
  }

  func commitLink(
    label: String, href: String, context: NativeLinkContext, session: Session,
    before: EditorSelection?, remove: Bool = false
  ) throws {
    guard current === session, session.store.warning == nil else { return }
    let range = context.range
    var address = href.trimmingCharacters(in: .whitespacesAndNewlines)
    if !remove {
      guard !address.isEmpty,
        !address.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
        let components = URLComponents(string: address),
        !["javascript", "data", "vbscript"].contains(components.scheme?.lowercased() ?? "")
      else { throw BundleFailure("请输入有效的链接地址。") }
      if address.hasPrefix("www.") { address = "https://" + address }
    }
    let originalSlice = try DocumentModel.slice(session.document, from: range.from, to: range.to)
    func flatten(_ nodes: [JSONValue]) -> [JSONValue] {
      nodes.flatMap {
        $0.type == "text" || $0.type == "hardBreak" || $0.type == "kangarooInlineMath"
          ? [$0] : flatten($0.children)
      }
    }
    let inline = flatten(originalSlice.content)
    let parsed = context.source.flatMap(MarkdownLinkSource.init)
    let title =
      parsed?.title ?? inline.first?["marks"].array.first(where: { $0.type == "link" })?["attrs"][
        "title"
      ].string ?? ""
    let display = label.isEmpty ? address : label
    let source = EditableLinks.compose(label: display, href: address, title: title)
    let attributes: JSONValue? =
      remove
      ? nil
      : .object([
        "href": .string(MarkdownLinkSource(source)?.href ?? address),
        "title": title.isEmpty ? .null : .string(title),
      ])
    var replacement: [JSONValue]
    if remove && parsed == nil {
      let document = try DocumentModel.setMark(
        session.document, from: range.from, to: range.to, name: "link", attributes: nil)
      change(
        document, session: session, rerender: true, afterSelection: before, undoSelection: before)
      refreshFormatTools()
      return
    }
    // Keep the label runs intact when only the address changes, including split marks.
    var labelRuns = inline
    if let parsed {
      let labelSlice = try DocumentModel.slice(
        session.document, from: range.from + 1, to: range.from + 1 + parsed.label.utf16.count)
      labelRuns = flatten(labelSlice.content)
    }
    if display != context.label || labelRuns.contains(where: { $0.type != "text" })
      || labelRuns.isEmpty
    {
      var node = labelRuns.first(where: { $0.type == "text" }) ?? JSONValue.text("")
      node["text"] = .string(remove ? display : EditableLinks.escapeLabel(display))
      labelRuns = [node]
    } else if parsed == nil && !remove {
      labelRuns = labelRuns.map { node in
        var copy = node
        copy["text"] = .string(EditableLinks.escapeLabel(node["text"].string))
        return copy
      }
    } else if remove {
      labelRuns = EditableLinks.unescapeLabelRuns(labelRuns)
    }
    if remove {
      replacement = labelRuns.map { DocumentModel.settingMark($0, name: "link", attributes: nil) }
    } else {
      var prefix = labelRuns.first ?? JSONValue.text("")
      var suffix = labelRuns.last ?? JSONValue.text("")
      prefix["text"] = .string("[")
      let escapedLength = EditableLinks.escapeLabel(display).utf16.count
      suffix["text"] = .string((source as NSString).substring(from: escapedLength + 1))
      replacement = ([prefix] + labelRuns + [suffix]).map {
        DocumentModel.settingMark($0, name: "link", attributes: attributes)
      }
    }
    let edit = try DocumentModel.replaceFitted(
      session.document, from: range.from, to: range.to,
      with: DocumentSlice(content: replacement))
    if !remove, completeImageInsertion(edit, session: session, before: before) { return }
    change(edit.document, session: session, rerender: true, afterPosition: edit.caret, undoSelection: before)
    refreshFormatTools()
  }
}
