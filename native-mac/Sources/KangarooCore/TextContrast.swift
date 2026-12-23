import Foundation

/// Relative luminance and contrast for opaque sRGB cell backgrounds.
public enum TextContrast {
  public static func luminance(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGFloat {
    func linear(_ value: CGFloat) -> CGFloat {
      value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
  }

  public static func ratio(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
    (max(a, b) + 0.05) / (min(a, b) + 0.05)
  }

  public static func prefersBlack(on background: CGFloat) -> Bool {
    ratio(0, background) >= ratio(1, background)
  }

  static func exportInk(on hex: String) -> String? {
    // HTMLClipboard has already normalized the background to #rrggbb.
    guard let rgb = Int(hex.dropFirst(), radix: 16) else { return nil }
    let background = luminance(CGFloat(rgb >> 16) / 255, CGFloat((rgb >> 8) & 255) / 255, CGFloat(rgb & 255) / 255)
    let ink = luminance(47 / 255, 38 / 255, 29 / 255)
    guard ratio(ink, background) < 4.5 else { return nil }
    return prefersBlack(on: background) ? "#000000" : "#ffffff"
  }
}
