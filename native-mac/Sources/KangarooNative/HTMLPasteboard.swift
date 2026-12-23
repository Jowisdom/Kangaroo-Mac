import AppKit
import KangarooCore
import UniformTypeIdentifiers

extension NativeApp {
  func clipboardHTML(_ slice: DocumentSlice, session: Session) throws -> String {
    try HTMLClipboard.render(slice) { reference in
      guard let relative = try DocumentAssets.relativePath(reference) else { return reference }
      let url = try assetURL(reference, session: session)
      let type = UTType(filenameExtension: url.pathExtension)
      if type?.conforms(to: .image) == true, let mime = type?.preferredMIMEType {
        let bytes = try session.stagedTree.files[relative] ?? Data(contentsOf: url)
        return "data:\(mime);base64,\(bytes.base64EncodedString())"
      }
      return url.absoluteString
    }
  }
  func htmlPaste(_ pasteboard: NSPasteboard, session: Session) throws -> (
    slice: DocumentSlice, assets: [String: Data]
  )? {
    guard let html = pasteboard.decodedClipboardHTML, !html.isEmpty else { return nil }
    let header = pasteboard.data(forType: .html).map { String(decoding: $0.prefix(4096), as: UTF8.self) } ?? ""
    let address = header.hasPrefix("Version:") ? header.components(separatedBy: .newlines)
      .first { $0.hasPrefix("SourceURL:") }.map { String($0.dropFirst(10)) } : nil
    var slice = try HTMLClipboard.parse(html, sourceAddress: address)
    var staged = session.stagedAssets
    var imported: [String: String] = [:]
    let explicitFiles = Set(
      (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        as? [URL] ?? []).map { $0.standardizedFileURL })
    slice.content = try DocumentAssets.map(slice.content) { reference in
      if let existing = imported[reference] { return existing }
      let bytes: Data
      let name: String
      if reference.lowercased().hasPrefix("data:image/"), let comma = reference.firstIndex(of: ",")
      {
        let header = String(reference[..<comma]).lowercased()
        guard header.hasSuffix(";base64"),
          let decoded = Data(
            base64Encoded: String(reference[reference.index(after: comma)...]),
            options: .ignoreUnknownCharacters), NSImage(data: decoded) != nil
        else { throw BundleFailure("剪贴板中的内嵌图片无法解码。") }
        bytes = decoded
        let mime = String(header.dropFirst(5).dropLast(7))
        name = "粘贴图片." + (UTType(mimeType: mime)?.preferredFilenameExtension ?? "png")
      } else if let url = URL(string: reference), url.isFileURL {
        let normalized = url.standardizedFileURL
        let roots = [session.store.resourceRoot, session.previewDirectory].map {
          $0.standardizedFileURL.path + "/"
        }
        guard
          explicitFiles.contains(normalized)
            || roots.contains(where: {
              normalized.path.hasPrefix($0)
                && normalized.resolvingSymlinksInPath().path.hasPrefix(
                  URL(fileURLWithPath: $0).resolvingSymlinksInPath().path + "/")
            })
        else {
          throw BundleFailure("HTML 引用了外部本地文件，请从 Finder 复制该文件后插入。")
        }
        guard try normalized.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw BundleFailure("HTML 附件不是普通文件。") }
        bytes = try Data(contentsOf: normalized)
        name = normalized.lastPathComponent
      } else if let relative = try DocumentAssets.relativePath(reference) {
        let url = try BundleStore.safeURL(relative, in: session.store.resourceRoot)
        guard staged[relative] != nil || FileManager.default.fileExists(atPath: url.path) else {
          throw BundleFailure("剪贴板缺少附件文件，请从原文档重新复制。")
        }
        return reference
      } else {
        return reference
      }
      let path =
        try reference.lowercased().hasPrefix("data:image/")
        ? AttachmentNames.image(
          root: session.store.resourceRoot, staged: staged, directories: session.stagedTree.directories)
        : AttachmentNames.unique(
          filename: name, root: session.store.resourceRoot, staged: staged,
          directories: session.stagedTree.directories, image: AttachmentNames.isImageFilename(name))
      staged[path] = bytes
      let replacement = DocumentAssets.encodedPath(path)
      imported[reference] = replacement
      return replacement
    }
    return (slice, staged)
  }
}

extension NSPasteboard {
  var decodedClipboardHTML: String? {
    guard let data = data(forType: .html) else { return nil }
    if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
      return String(data: data, encoding: .utf16)
    }
    // CF_HTML offsets are bytes, including the header and any multibyte text.
    var markup = data
    if data.starts(with: "Version:".utf8) {
      let header = String(decoding: data.prefix(4096), as: UTF8.self)
      func offset(_ name: String) -> Int? {
        guard let range = header.range(of: name + ":") else { return nil }
        return Int(header[range.upperBound...].prefix(while: { !$0.isNewline }).trimmingCharacters(in: .whitespaces))
      }
      for field in ["HTML", "Fragment"] {
        if let start = offset("Start" + field), let end = offset("End" + field),
          start >= 0, end > start, end <= data.count {
          markup = data.subdata(in: start..<end)
          break
        }
      }
    }
    return (String(data: markup, encoding: .utf8) ?? String(data: markup, encoding: .windowsCP1252))?
      .trimmingCharacters(in: CharacterSet(charactersIn: "\0\u{feff}"))
  }
}
