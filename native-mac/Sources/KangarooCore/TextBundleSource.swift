import Foundation

/// Mirrors textbundle-import.js inspectSource, including empty folders,
/// depth-first traversal, JavaScript UTF-16 ordering and JSON property order.
public enum TextBundleSource {
  static func digest(_ inventory: [String: String]) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    let paths = inventory.keys.filter { !$0.isEmpty }.sorted { a, b in
      let lhs = a.split(separator: "/"), rhs = b.split(separator: "/")
      for (l, r) in zip(lhs, rhs) where !l.utf16.elementsEqual(r.utf16) {
        return l.utf16.lexicographicallyPrecedes(r.utf16)
      }
      return lhs.count < rhs.count
    }
    let entries = try paths.map { path in
      let name = String(decoding: try encoder.encode(path), as: UTF8.self)
      let value = inventory[path]!
      let detail = value == "directory" ? "\"directory\":true" : "\"hash\":\"\(value)\""
      return "{\"relative\":\(name),\(detail)}"
    }
    return BundleStore.hash(Data(("[" + entries.joined(separator: ",") + "]").utf8))
  }

  public static func digest(of url: URL) throws -> String {
    guard let inventory = try BundleDestination.inventory(url) else { throw CocoaError(.fileReadNoSuchFile) }
    return try digest(inventory)
  }

  /// Only a matching manifest authorizes reuse. A stale registry entry on its
  /// own must never cause a different note to be opened.
  public static func previousCopy(of source: URL, registered: URL?) -> (url: URL, digest: String)? {
    func match(_ url: URL) -> (url: URL, digest: String)? {
      guard url.pathExtension.lowercased() == "kangaroo",
        let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
        info.isDirectory == true, info.isSymbolicLink != true,
        let path = try? BundleStore.safeURL("manifest.json", in: url),
        let bytes = try? Data(contentsOf: path),
        let manifest = try? JSONDecoder().decode(JSONValue.self, from: bytes),
        !LegacyImport.requiresImport(url) else { return nil }
      let ref = manifest["textbundleImport"]
      guard ref["sourcePath"].string.hasPrefix("/"),
        URL(fileURLWithPath: ref["sourcePath"].string).standardizedFileURL.path == source.standardizedFileURL.path
      else { return nil }
      return (url.standardizedFileURL, ref["sourceDigest"].string)
    }
    if let registered, let item = match(registered) { return item }
    let siblings = (try? FileManager.default.contentsOfDirectory(at: source.deletingLastPathComponent(),
      includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    for url in siblings.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
      if let item = match(url) { return item }
    }
    return nil
  }
}
