import AppKit

enum NativeRuntime {
  #if KANGAROO_DISTRIBUTION
  static let checking = false
  #else
  static let checking = CommandLine.arguments.contains("--ui-smoke")
  #endif
  // A failed restore must not keep the user locked out of every other note.
  // Shift is sampled once. Never persist a bypass in the normal profile.
  static let safeMode = !checking && (CommandLine.arguments.contains("--safe-mode")
    || (Bundle.main.bundleURL.pathExtension == "app" && NSEvent.modifierFlags.contains(.shift)))
  private static let temporarySuite = "com.wisdom.kangaroo.safe." + UUID().uuidString
  static let preferences: UserDefaults = {
    guard safeMode else { return .standard }
    guard let isolated = UserDefaults(suiteName: temporarySuite) else {
      fputs("Could not start with isolated settings.\n", stderr)
      exit(1)
    }
    return isolated
  }()

  static func finish() {
    if safeMode { preferences.removePersistentDomain(forName: temporarySuite) }
  }

  static var version: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
  }
}
