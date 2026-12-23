import Foundation

public enum NativeResources {
  public static func file(_ name: String, extension suffix: String) -> URL? {
    Bundle.module.url(forResource: name, withExtension: suffix)
  }
}
