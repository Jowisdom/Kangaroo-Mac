import Foundation

public struct ThemePalette: Decodable {
  public let id: String
  public let name: String
  public let colors: [String: [Double]]
  public var isDark: Bool { id.hasPrefix("dark-") }
  public static let all: [ThemePalette] = {
    guard let url = Bundle.module.url(forResource: "Themes", withExtension: "json"),
      let bytes = try? Data(contentsOf: url),
      let result = try? JSONDecoder().decode([ThemePalette].self, from: bytes)
    else { preconditionFailure("Missing native theme palettes") }
    return result
  }()
  public static func named(_ id: String?) -> ThemePalette {
    all.first { $0.id == id } ?? all.first { $0.id == "dark-ocean" }!
  }
}
