import Foundation
import KangarooCore

extension NativeApp {
  func scheduleSource(_ item: WorkspaceTodo) throws -> (BundleStore, Session?) {
    if let session = sessions.first(where: { $0.store.url.path == item.url.path }) {
      if let warning = session.store.warning { throw BundleFailure(warning) }
      return (session.store, session)
    }
    guard let workspace, workspaceContainsTodo(at: item.url) else { throw BundleFailure("待办已更改或不存在，请刷新后重试。") }
    let store = try BundleStore(url: item.url, workspaceRoot: workspace, legacyCacheDirectory: legacyDatabaseCacheDirectory)
    if let warning = store.warning { throw BundleFailure(warning) }
    return (store, nil)
  }

  @discardableResult func editTodoSchedule(_ item: WorkspaceTodo, schedule: JSONValue?, title: String?, checked: Bool?, recordCalendarUndo: Bool = false) throws -> URL {
    let (store, session) = try scheduleSource(item)
    if let session { try requireAutomaticSaveFinished(session) }
    let source = session?.document ?? store.originalDocument
    let indexed = session == nil || session !== current
    let entry = try resolveWorkspaceTodo(item, in: source, indexed: indexed)
    let original = source.node(at: entry.path)
    var task = original
    let id = entry.id.isEmpty ? "task-" + UUID().uuidString.lowercased() : entry.id
    let datedName = DocumentTodo.isDatedDiary(item.url)
    let diary = isWorkspaceDiary(item.url) && datedName
    let owned = session?.isUntitled != true && (diary || task["attrs"]["calendarDiaryOwned"].bool || task["attrs"]["calendar"]["diaryOwned"].bool)
    task["attrs"]["id"] = .string(id)
    task["attrs"]["calendarDiaryOwned"] = .bool(owned)
    if let schedule {
      guard let normalized = TodoSchedule(schedule) else { throw BundleFailure("日程的起止时间无效。") }
      task["attrs"]["calendar"] = normalized.calendarAttributes(diaryOwned: session?.isUntitled == true ? schedule["diaryOwned"].bool : owned)
    } else { task["attrs"]["calendar"] = .null }
    if let title, title != item.entry.text { task = Self.renamingScheduledTask(task, to: title) }
    if let checked, checked != item.entry.checked {
      task["attrs"]["checked"] = .bool(checked)
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      task["attrs"]["completedAt"] = checked ? .string(formatter.string(from: dateTodoClock())) : .null
    }
    let calendarEdit = recordCalendarUndo || calendarWorkspace != nil
    let projection: Markdown.ProjectionStyle = calendarEdit ? .v3TodoDocument : .literalSafe
    let previousDay = entry.schedule?.start ?? (datedName ? String(item.url.lastPathComponent.prefix(10)) : "")
    func didSave(at url: URL) -> URL {
      if recordCalendarUndo {
        // The destination can be a different diary. The assigned identity
        // survives that move, while its old path and ordinal may no longer exist.
        var identity = entry
        identity.id = id
        let old = original["attrs"]["calendar"]
        let inferred = old == .null && diary ? JSONValue.object(["startDate":.string(previousDay),"endDate":.string(previousDay),"allDay":.bool(true)]) : nil
        calendarUndo = (WorkspaceTodo(url: url,entry: identity), old == .null ? inferred : old)
      }
      return url
    }
    if owned, schedule != nil, !previousDay.isEmpty, task["attrs"]["calendar"]["startDate"].string != previousDay {
      let nextDay = task["attrs"]["calendar"]["startDate"].string
      guard let workspace else { throw BundleFailure("请先打开工作空间并选择有效日期。") }
      let snapshot = try DocumentAssets.captureTree([task], root: store.url, staged: session?.stagedTree ?? AssetTree())
      let target = try appendDiaryTask(task, day: nextDay, in: workspace, snapshot: snapshot, excluding: store.url, includeDiaryParagraph: calendarEdit)
      if target.standardizedFileURL.path != store.url.path {
        do {
          try persistTodoEdit(store: store, session: session, registerUndo: false, markdownStyle: projection) { live in
            let match = try self.resolveWorkspaceTodo(item, in: live, indexed: indexed)
            guard live.node(at: match.path) == original else { throw BundleFailure("原待办在移动时发生了变化。") }
            return try self.removingDocumentTodo(match, from: live, indexed: indexed)
          }
        } catch {
          throw BundleFailure("目标文档已保存，但无法移除原待办。两处可能都保留了该待办，请检查后重试。")
        }
        return didSave(at: target)
      }
    }
    var updated = source
    updated.replace(at: entry.path, with: task)
    if let session, session.isUntitled {
      let caret = selection()
      change(updated, session: session, rerender: session === current, afterSelection: caret)
    } else { try persistTodoEdit(store: store, session: session, registerUndo: false, markdownStyle: projection) { _ in updated } }
    return didSave(at: store.url)
  }

  private static func renamingScheduledTask(_ task: JSONValue, to title: String) -> JSONValue {
    var result = task
    var children = task.children
    let blocks = children.indices.filter { ["paragraph", "heading", "codeBlock"].contains(children[$0].type) }
    let firstWithText = blocks.first { !DocumentSearch.text(children[$0]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    guard let i = firstWithText ?? blocks.first else {
      result["content"] = .array([.paragraph(title)] + children)
      return result
    }
    let runs = children[i].children
    if runs.allSatisfy({ $0.type == "text" }) {
      let old = runs.map { $0["text"].string }.joined()
      let pattern = #"\s*@\+\d{4}-\d{2}-\d{2}(?: \d{2}:\d{2})?\s*$"#
      let suffix = old.range(of: pattern, options: .regularExpression).map { String(old[$0]) } ?? ""
      let new = title.range(of: pattern, options: .regularExpression) == nil ? title + suffix : title
      let oldChars = Array(old), newChars = Array(new)
      let leading = zip(oldChars, newChars).prefix { $0 == $1 }.count
      let trailing = zip(oldChars.dropFirst(leading).reversed(), newChars.dropFirst(leading).reversed()).prefix { $0 == $1 }.count
      let prefixLength = String(oldChars.prefix(leading)).utf16.count
      let suffixLength = String(oldChars.suffix(trailing)).utf16.count
      func slice(_ range: NSRange) -> [JSONValue] {
        var location = 0
        return runs.compactMap { node in
          let text = node["text"].string as NSString
          let overlap = NSIntersectionRange(range, NSRange(location: location, length: text.length))
          defer { location += text.length }
          guard overlap.length > 0 else { return nil }
          var copy = node
          copy["text"] = .string(text.substring(with: NSRange(location: overlap.location - location, length: overlap.length)))
          return copy
        }
      }
      var content = slice(NSRange(location: 0, length: prefixLength))
      let insert = String(newChars.dropFirst(leading).dropLast(trailing))
      if !insert.isEmpty {
        var node = JSONValue.text(insert)
        let marks = (content.last ?? runs.first)?["marks"] ?? .null
        if marks != .null { node["marks"] = marks }
        content.append(node)
      }
      content += slice(NSRange(location: old.utf16.count - suffixLength, length: suffixLength))
      children[i]["content"] = .array(content)
    } else { children[i]["content"] = .array([.text(title)]) }
    result["content"] = .array(children)
    return result
  }
}
