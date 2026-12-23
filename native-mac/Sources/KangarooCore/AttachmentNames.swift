import Darwin
import Foundation

public enum AttachmentNames {
  public static func isImageFilename(_ name: String) -> Bool {
    [
      "png", "jpg", "jpeg", "gif", "webp", "avif", "bmp", "svg", "tif", "tiff", "ico", "heic",
      "heif",
    ].contains(URL(fileURLWithPath: name).pathExtension.lowercased())
  }
  private static let recoveryRoots = [
    ".kangaroo-session-history", ".kangaroo-recovery", "recovery", ".kangaroo-recoery",
  ]
  private static func exists(_ file: URL, recovery: Bool = false) throws -> Bool {
    var info = stat()
    if lstat(file.path, &info) == 0 { return true }
    if errno == ENOENT || recovery && errno == ENOTDIR { return false }
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
  private static func occupied(
    _ relative: String, root: URL, staged: [String: Data], directories: Set<String>
  ) throws -> Bool {
    let parent = (relative as NSString).deletingLastPathComponent
    _ = try BundleStore.safeURL(parent, in: root)
    let caseSensitive =
      (try? root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        .volumeSupportsCaseSensitiveNames) ?? true
    func key(_ path: String) -> String {
      caseSensitive
        ? path : path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }
    let candidate = key(relative)
    guard !staged.keys.contains(where: { candidate.hasPrefix(key($0) + "/") }) else {
      throw BundleFailure("附件目标目录被同名暂存文件占用。")
    }
    if staged.keys.contains(where: { key($0) == candidate || key($0).hasPrefix(candidate + "/") })
      || directories.contains(where: { key($0) == candidate || key($0).hasPrefix(candidate + "/") })
    {
      return true
    }
    if try exists(root.appendingPathComponent(relative)) { return true }
    let basename = (relative as NSString).lastPathComponent
    let kind = (parent as NSString).lastPathComponent
    for recovery in recoveryRoots {
      for reserved in Set([recovery + "/" + relative, recovery + "/" + kind + "/" + basename]) {
        _ = try BundleStore.safeURL((reserved as NSString).deletingLastPathComponent, in: root)
        if try exists(root.appendingPathComponent(reserved), recovery: true) { return true }
      }
    }
    return false
  }
  /// Node's path.parse keeps the final dot in the extension ("a." -> "a-01.").
  private static func components(_ name: String) -> (String, String) {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
    return (String(name[..<dot]), String(name[dot...]))
  }
  private static func fitted(_ stem: String, suffix: String, ext: String) -> String {
    var ext = ext
    var stem = stem
    while ext.utf8.count > 80 { ext.removeLast() }
    while (stem + suffix + ext).utf8.count > 255 && !stem.isEmpty { stem.removeLast() }
    return (stem.isEmpty ? "attachment" : stem) + suffix + ext
  }
  public static func unique(
    filename: String, root: URL, staged: [String: Data], directories: Set<String> = [],
    image: Bool = false
  ) throws -> String {
    let name = filename.split(separator: "/").last.map(String.init) ?? ""
    guard !name.isEmpty, name != ".", name != "..", !name.contains("\\"), !name.contains("\0")
    else { throw BundleFailure("附件名称无效。") }
    let (stem, ext) = components(name)
    var index = 0
    while true {
      let suffix = index == 0 ? "" : "-" + String(format: "%02d", index)
      let candidate =
        name.utf8.count <= 255 && index == 0 ? name : fitted(stem, suffix: suffix, ext: ext)
      let relative = (image ? "attachments/images/" : "attachments/") + candidate
      if try !occupied(relative, root: root, staged: staged, directories: directories) {
        _ = try BundleStore.safeURL(relative, in: root)
        return relative
      }
      index += 1
    }
  }
  public static func image(
    root: URL, staged: [String: Data], directories: Set<String> = [], date: Date = Date(),
    nonce: String = UUID().uuidString
  ) throws -> String {
    let token = String(nonce.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))
    guard token.count == 12, token.allSatisfy({ $0.isHexDigit }) else {
      throw BundleFailure("图片名称标识无效。")
    }
    let stamp = ISO8601DateFormatter().string(from: date).replacingOccurrences(of: "-", with: "")
      .replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "T", with: "-")
    var index = 0
    while true {
      let suffix = index == 0 ? "" : "-" + String(format: "%02d", index)
      let path = "attachments/images/image-" + stamp + "-" + token + suffix + ".png"
      if try !occupied(path, root: root, staged: staged, directories: directories) {
        _ = try BundleStore.safeURL(path, in: root)
        return path
      }
      index += 1
    }
  }
}
