import AppKit
import CoreText
import KangarooCore

struct EditorTypography: Codable, Equatable {
  static let key = "codex.typography.settings.v1"
  var uiFont = "ui-system", uiFontCustom = ""
  var editorFont = "editor-system", editorFontCustom = ""
  var uiFontSize = 14, editorFontSize = 16
  var editorLineHeight = 1.3, editorParagraphSpacing = 4.0

  private static let registerFonts: Void = {
    for family in ["Sans", "Mono"] {
      for face in ["Regular", "Bold"] {
        if let url = NativeResources.file("IBMPlex\(family)-\(face)", extension: "ttf") {
          CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
      }
    }
  }()
  static func load(_ defaults: UserDefaults?) -> Self {
    let prefs = settingsObject(defaults, key)
    var result = Self()
    result.uiFont = prefs["uiFont"] as? String ?? result.uiFont
    result.editorFont = prefs["editorFont"] as? String ?? result.editorFont
    result.uiFontCustom = prefs["uiFontCustom"] as? String ?? ""
    result.editorFontCustom = prefs["editorFontCustom"] as? String ?? ""
    result.uiFontSize = Int(number(prefs["uiFontSize"], 14, 12...18).rounded())
    result.editorFontSize = Int(number(prefs["editorFontSize"], 16, 12...24).rounded())
    result.editorLineHeight = number(prefs["editorLineHeight"], 1.3, 1...2)
    result.editorParagraphSpacing = number(prefs["editorParagraphSpacing"], 4, 0...20)
    return result
  }

  func font(editor: Bool, size: CGFloat, bold: Bool = false) -> NSFont {
    let choice = editor ? editorFont : uiFont
    if choice == "editor-plex-mono" || choice == "ui-plex" {
      _ = Self.registerFonts
      let name = (editor ? "IBMPlexMono" : "IBMPlexSans") + (bold ? "-Bold" : "-Regular")
      if let font = NSFont(name: name, size: size) { return font }
    } else if choice == "custom" {
      let family = editor ? editorFontCustom : uiFontCustom
      if let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)
        ?? NSFont(name: family, size: size) {
        return bold ? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) : font
      }
    }
    if editor, let font = NSFont(name: bold ? "Menlo-Bold" : "Menlo-Regular", size: size) { return font }
    return NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
  }

  func ui(_ size: CGFloat, bold: Bool = false) -> NSFont {
    font(editor: false, size: max(9, size + CGFloat(uiFontSize - 14)), bold: bold)
  }
  var characterWidth: CGFloat {
    ("0" as NSString).size(withAttributes: [.font: font(editor: true, size: CGFloat(editorFontSize))]).width
  }
}

func settingsObject(_ defaults: UserDefaults?, _ key: String) -> [String: Any] {
  if let dictionary = defaults?.dictionary(forKey: key) { return dictionary }
  guard let raw = defaults?.string(forKey: key),
    let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { return [:] }
  return object
}

func number(_ value: Any?, _ fallback: Double, _ limits: ClosedRange<Double>) -> Double {
  guard let number = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init),
    number.isFinite else { return fallback }
  return min(limits.upperBound, max(limits.lowerBound, number))
}

struct MediaPosition: Equatable {
  static let key = "codex.inline.media.position.v1"
  static let choices = ["left", "center", "right", "offset"]
  var position = "offset", leftOffset = 5.0
  static func load(_ defaults: UserDefaults?) -> Self {
    let prefs = settingsObject(defaults, key)
    let position = prefs["position"] as? String ?? ""
    return Self(position: choices.contains(position) ? position : "offset",
      leftOffset: (number(prefs["leftOffset"], 5, 0...40) * 10).rounded() / 10)
  }
}

struct CalendarEventAppearance: Equatable {
  static let key = "native.calendar.eventTint.v1"
  static let range = 5.0...100.0
  var light = 28, dark = 24

  static func load(_ defaults: UserDefaults?) -> Self {
    let prefs = settingsObject(defaults, key)
    var result = Self()
    result.light = Int(number(prefs["light"], Double(result.light), range).rounded())
    result.dark = Int(number(prefs["dark"], Double(result.dark), range).rounded())
    return result
  }

  subscript(palette: ThemePalette) -> Int {
    get { palette.isDark ? dark : light }
    set { if palette.isDark { dark = newValue } else { light = newValue } }
  }

  func colors(for tint: NSColor, checked: Bool, palette: ThemePalette) -> (surface: NSColor, ink: NSColor, time: NSColor) {
    let strength = CGFloat(self[palette]) / 100
    // Completed tasks keep their muted style, including the original 7% on dark backgrounds.
    let alpha = checked ? strength * (palette.isDark ? 7.0 / 24.0 : 0.6) : strength
    let surface = NativeTheme.composite(tint.withAlphaComponent(alpha), over: palette.color("editor-bg-start"))
    let ink = NativeTheme.readableInk(palette.color(checked ? "text-muted" : "text"), on: surface)
    return (surface, ink, checked ? ink : NativeTheme.readableInk(tint, on: surface))
  }
}

struct AppPreferences {
  static let featureKey = "codex.feature.visibility.v1"
  static let layoutKey = "codex.layout.settings.v1"
  var typography = EditorTypography()
  var media = MediaPosition()
  var outline = OutlineAppearance()
  var calendarAppearance = CalendarEventAppearance()
  var theme = "dark-ocean", language = "zh"
  var editorWidth = 94.0, leftWidth = 22.0, rightWidth = 24.0
  var treeSpacing = 4.0, todoSpacing = 3.0
  var pomodoro = true, retention = 0
}

extension NativeApp {
  func preferencesSnapshot() -> AppPreferences {
    let layout = navigationLayoutPreferences()
    let prefs = settingsObject(sidebarLayoutDefaults, AppPreferences.layoutKey)
    return AppPreferences(typography: typography, media: mediaPosition, outline: outline.settings,
      calendarAppearance: calendarAppearance,
      theme: NativeTheme.current.id, language: NativeLanguage.current,
      editorWidth: layout.editor, leftWidth: documentSplit.workspacePercent, rightWidth: documentSplit.detailPercent,
      treeSpacing: number(prefs["workspaceTreeItemSpacing"], 4, 0...12),
      todoSpacing: number(prefs["todoItemSpacing"], 3, 0...12),
      pomodoro: pomodoroEnabled, retention: configuredTrashRetention ?? 0)
  }

  func loadDisplayPreferences() {
    let defaults = sidebarLayoutDefaults
    typography = EditorTypography.load(defaults)
    mediaPosition = MediaPosition.load(defaults)
    calendarAppearance = CalendarEventAppearance.load(defaults)
    let layout = settingsObject(defaults, AppPreferences.layoutKey)
    tree.spacing = number(layout["workspaceTreeItemSpacing"], 4, 0...12)
    todoRows.spacing = number(layout["todoItemSpacing"], 3, 0...12)
    blocks.spacing = typography.editorParagraphSpacing
    workspaceHeading.font = typography.ui(12, bold: true)
    let enabled = settingsObject(defaults, AppPreferences.featureKey)["pomodoro"] as? Bool ?? true
    if !enabled && visibleDetailPanel == .pomodoro { toggleDetailPanel(.pomodoro) }
    pomodoroEnabled = enabled
    if !enabled && lastDetailPanel == .pomodoro { lastDetailPanel = .todo }
    pomodoroPaneButton?.isHidden = !enabled
    pomodoroPaneButton?.isEnabled = enabled
  }

  func savePreferences(_ values: AppPreferences, changeRetention: Bool) {
    guard let defaults = sidebarLayoutDefaults else { return }
    func store(_ key: String, _ object: [String: Any]) {
      if let data = try? JSONSerialization.data(withJSONObject: object) {
        defaults.set(String(decoding: data, as: UTF8.self), forKey: key)
      }
    }
    if let data = try? JSONEncoder().encode(values.typography) {
      defaults.set(String(decoding: data, as: UTF8.self), forKey: EditorTypography.key)
    }
    store(AppPreferences.layoutKey, ["editorWidth": values.editorWidth, "sidebarWidth": values.leftWidth,
      "previewWidth": navigationLayoutPreferences().preview, "workspaceTreeItemSpacing": values.treeSpacing,
      "todoItemSpacing": values.todoSpacing])
    store(MediaPosition.key, ["position": values.media.position, "leftOffset": values.media.leftOffset])
    defaults.set(["light": values.calendarAppearance.light, "dark": values.calendarAppearance.dark],
      forKey: CalendarEventAppearance.key)
    store(AppPreferences.featureKey, ["pomodoro": values.pomodoro])
    documentSplit.workspacePercent = values.leftWidth
    documentSplit.detailPercent = values.rightWidth
    saveDetailLayout(visibilityChanged: false)
    outline.settings = values.outline
    outlinePreferences.set(try? JSONEncoder().encode(values.outline), forKey: OutlineAppearance.preference)
    if changeRetention { saveTrashRetention(values.retention) }
    defaults.set(values.theme, forKey: NativeTheme.preference)
    defaults.set(values.language, forKey: NativeLanguage.key)
    NativeLanguage.current = values.language
    loadDisplayPreferences()
    buildMenu()
    documentSplit.layoutPanes()
    reloadWorkspaceTree()
    applyTheme(values.theme, persist: false)
    refreshLanguage()
  }
}
