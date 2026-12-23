import Foundation

/// Matches the existing macOS renderer's link target rules, without launching anything.
public enum LinkTarget: Equatable {
  case file(URL)
  case external(URL)
  public var url: URL {
    switch self {
    case .file(let url), .external(let url): return url
    }
  }
  public var isFile: Bool {
    if case .file = self { return true }
    return false
  }

  /// JavaScript decodeURI leaves reserved delimiters escaped; malformed input stays literal.
  public static func decodeURI(_ source: String) -> String {
    guard source.removingPercentEncoding != nil else { return source }
    let reserved = Set(";/?:@&=+$,#".utf8)
    let bytes = Array(source.utf8)
    var result: [UInt8] = []
    var index = 0
    while index < bytes.count {
      if bytes[index] == 37, index + 2 < bytes.count,
        let code = UInt8(
          String(decoding: bytes[(index + 1)...(index + 2)], as: UTF8.self), radix: 16),
        reserved.contains(code)
      {
        result += Array("%25".utf8) + Array(bytes[(index + 1)...(index + 2)])
        index += 3
      } else {
        result.append(bytes[index])
        index += 1
      }
    }
    return String(decoding: result, as: UTF8.self).removingPercentEncoding ?? source
  }
  public static func resolve(
    _ href: String, document: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) throws -> LinkTarget? {
    let value = decodeURI(href.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !value.isEmpty, !value.hasPrefix("#") else { return nil }
    guard !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
      throw BundleFailure("链接包含无效控制字符。")
    }
    if value.range(of: #"^[a-zA-Z][a-zA-Z\d+.-]*:"#, options: .regularExpression) != nil {
      guard let url = URL(string: value), let scheme = url.scheme?.lowercased() else {
        throw BundleFailure("链接地址无效。")
      }
      if scheme == "file" {
        guard url.host == nil || url.host == "" || url.host?.lowercased() == "localhost",
          !url.path(percentEncoded: true).lowercased().contains("%2f"),
          url.path.hasPrefix("/")
        else { throw BundleFailure("文件链接地址无效。") }
        return .file(URL(fileURLWithPath: url.path).standardizedFileURL)
      }
      guard ["http", "https", "mailto", "zotero"].contains(scheme) else { return nil }
      if ["http", "https"].contains(scheme), url.host?.isEmpty != false {
        throw BundleFailure("网页链接缺少主机地址。")
      }
      return .external(url)
    }
    let target: URL
    if value.hasPrefix("~/") {
      target = home.appendingPathComponent(String(value.dropFirst(2)))
    } else if value.hasPrefix("/") {
      target = URL(fileURLWithPath: value)
    } else {
      let base =
        ["md", "markdown"].contains(document.pathExtension.lowercased())
        ? document.deletingLastPathComponent() : document
      target = base.appendingPathComponent(value)
    }
    return .file(target.standardizedFileURL)
  }
}
