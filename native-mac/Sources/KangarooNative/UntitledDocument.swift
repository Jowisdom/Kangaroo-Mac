import AppKit
import KangarooCore

struct NativeSaveDestination {
  let url: URL
  var replacing: BundleDestination? = nil
}

extension Session {
  var isRecoveredDraft: Bool { isUntitled && draftRecovery?.restored == true }

  func requireNewRecoveryDestination(_ url: URL) throws {
    guard isRecoveredDraft else { return }
    guard url.pathExtension.lowercased() == "kangaroo",
      !FileManager.default.fileExists(atPath: url.path) else {
      throw BundleFailure(NativeLanguage.current == "en"
        ? "Choose a new .kangaroo filename. A recovered draft cannot replace an existing document."
        : "请为恢复副本选择新的 .kangaroo 文件名。恢复的草稿不能替换已有文档。")
    }
  }

  static func untitled(recoveryRoot: URL? = nil) throws -> Session {
    let draft = try recoveryRoot.map { try DraftRecovery.create(in: $0) }
    let directory = draft?.directory ?? FileManager.default.temporaryDirectory.appendingPathComponent(
      "kangaroo-untitled-" + UUID().uuidString)
    do {
      let session = try Session(
        BundleStore.create(at: directory.appendingPathComponent("未命名.kangaroo")))
      session.untitledDirectory = directory
      session.draftRecovery = draft
      return session
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw error
    }
  }

  func removeUntitledBackingStore() {
    if let directory = untitledDirectory {
      if let draftRecovery { draftRecovery.discard() }
      else { try? FileManager.default.removeItem(at: directory) }
      draftRecovery = nil
      untitledDirectory = nil
    }
  }

  var suggestedSaveTitle: String {
    guard isUntitled else { return title }
    // The original derives this suggestion from its Markdown projection, so
    // quoted/nested headings and formatting must follow that same projection.
    let markdown = (try? Markdown.render(document, style: .filenameSuggestion)) ?? ""
    let heading = markdown.components(separatedBy: .newlines).compactMap { line -> String? in
      guard let prefix = line.range(of: #"^\s{0,3}#{1,6}\s+"#, options: .regularExpression) else {
        return nil
      }
      let title = String(line[prefix.upperBound...])
        .replacingOccurrences(of: #"\s+#+\s*$"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return title.isEmpty ? nil : title
    }.first
    let recoveredName = draftRecovery?.origin.map { (($0.name as NSString).lastPathComponent as NSString).deletingPathExtension }
    let candidate = (recoveredName ?? heading ?? "未命名文档")
      .replacingOccurrences(of: #"[<>:"/\\|?*\x00-\x1F]"#, with: "_", options: .regularExpression)
      .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .replacingOccurrences(of: #"[. ]+$"#, with: "", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return candidate.isEmpty ? "未命名文档" : candidate
  }
}

extension NativeApp {
  func appendDraft(_ session: Session) {
    let numbers = Set(sessions.filter(\.isUntitled).map(\.draftNumber))
    while numbers.contains(session.draftNumber) { session.draftNumber += 1 }
    sessions.append(session)
  }

  @discardableResult func newUntitledDocument() throws -> Session {
    let session = try Session.untitled(recoveryRoot: draftRecoveryRoot)
    calendarWorkspace?.close()
    let previous = current
    captureTabState()
    appendDraft(session)
    activeIndex = sessions.count - 1
    session.editorSelection = EditorSelection(path: [0], range: NSRange(location: 0, length: 0))
    render(switchingFrom: previous)
    restoreTabState()
    return session
  }

  func makeSavePanel(for session: Session, copy: Bool) -> NSSavePanel {
    let panel = NSSavePanel()
    if session.store.isMarkdownFile {
      let url = session.store.url
      panel.title = NativeLanguage.text("另存为 Markdown")
      panel.nameFieldStringValue = session.title + " copy." + url.pathExtension
      panel.directoryURL = url.deletingLastPathComponent()
      panel.canCreateDirectories = true
      panel.isExtensionHidden = false
      return panel
    }
    let english = NativeLanguage.current == "en"
    panel.title = session.isUntitled ? (english ? "Save Kangaroo Document" : "保存 Kangaroo 文档")
      : NativeLanguage.text("另存为 Kangaroo 文档")
    var title = session.suggestedSaveTitle
    if session.isUntitled && title == "未命名文档" {
      title = NativeLanguage.text(title) + (session.draftNumber > 1 ? " \(session.draftNumber)" : "")
    }
    let suffix: String
    if session.isRecoveredDraft {
      panel.title = english ? "Save Recovered Copy" : "保存恢复副本"
      panel.message = english
        ? "Choose a new .kangaroo filename. Existing documents cannot be replaced."
        : "请选择新的 .kangaroo 文件名。恢复副本不能替换已有文档。"
      suffix = english ? " recovered.kangaroo" : " 恢复副本.kangaroo"
    } else {
      suffix = (copy && !session.isUntitled ? (english ? " copy" : " 副本") : "") + ".kangaroo"
    }
    // A pasted heading can exceed the filesystem's byte limit. Keep each
    // composed character intact and reserve the extension before displaying it.
    var name = ""
    for character in title {
      guard name.utf8.count + String(character).utf8.count + suffix.utf8.count <= 255 else { break }
      name.append(character)
    }
    panel.nameFieldStringValue = (name.isEmpty ? NativeLanguage.text("未命名文档") : name) + suffix
    panel.directoryURL =
      session.isUntitled ? workspace : session.store.url.deletingLastPathComponent()
    panel.canCreateDirectories = true
    panel.treatsFilePackagesAsDirectories = false
    panel.isExtensionHidden = false
    return panel
  }

  func chooseSaveDestination(for session: Session, copy: Bool) throws -> NativeSaveDestination? {
    if let saveDestinationProvider { return try saveDestinationProvider(session, copy) }
    let panel = makeSavePanel(for: session, copy: copy)
    guard panel.runModal() == .OK, let chosen = panel.url else { return nil }
    if session.isRecoveredDraft {
      let target = chosen.pathExtension.isEmpty ? chosen.appendingPathExtension("kangaroo") : chosen
      try session.requireNewRecoveryDestination(target)
      return NativeSaveDestination(url: target)
    }
    let target: URL
    if session.store.isMarkdownFile {
      target = chosen.pathExtension.isEmpty ? chosen.appendingPathExtension(session.store.url.pathExtension) : chosen
      guard LegacyImport.markdownExtensions.contains(target.pathExtension.lowercased()) else {
        throw BundleFailure("请选择 Markdown 文件扩展名。")
      }
    } else {
      target = chosen.pathExtension.lowercased() == "kangaroo"
        ? chosen : chosen.appendingPathExtension("kangaroo")
    }
    // Appending an extension changes the path the panel confirmed. Never infer
    // replacement approval for that different destination.
    if target == chosen, FileManager.default.fileExists(atPath: target.path) {
      do {
        let expected = try ManualSaveWork(cancellable: true, inspecting: true).run(
          name: target.lastPathComponent, owner: window
        ) { token in
          let result = try BundleDestination.inspect(target, checking: { try token.checkpoint("") })
          try token.checkpoint("commit")
          return result
        }
        return NativeSaveDestination(url: target, replacing: expected)
      } catch let error as CocoaError where error.code == .userCancelled { return nil }
    }
    return NativeSaveDestination(url: target)
  }

  @discardableResult func saveSession(_ session: Session) throws -> Bool {
    try requireAutomaticSaveFinished(session)
    do { return try withAutomaticSavingSuspended { try saveSessionNow(session) } }
    catch {
      if let conflict = error as? BundleFileConflict {
        session.automaticSaveError = conflict.localizedDescription
        session.saveConflict = true
        session.autoWriteConflict = false
        session.preservedConflictURL = conflict.preservedAt
        if current === session { refreshTitle() }
      }
      scheduleDraftCheckpoint(session)
      flushDraftCheckpoint(session)
      throw error
    }
  }

  private func saveSessionNow(_ session: Session) throws -> Bool {
    guard sessions.contains(where: { $0 === session }) else { return false }
    if current === session, let text = focused, text.hasMarkedText() { text.unmarkText() }
    let caret = current === session ? selection() : nil
    if session.isUntitled {
      guard let destination = try chooseSaveDestination(for: session, copy: false) else {
        if current === session { restoreSelection(caret) }
        return false
      }
      guard try saveChosenDestination(session, destination) else {
        if current === session { restoreSelection(caret) }
        return false
      }
    } else {
      try writeNoteInPlace(session)
    }
    return true
  }
}
