import Foundation
import KangarooCore

extension NativeApp {
  @discardableResult func convertTodoToProject(_ item: WorkspaceTodo) throws -> URL {
    guard let workspace else { throw BundleFailure("请先打开工作空间。") }
    let (store, session) = try scheduleSource(item)
    if let session { try requireAutomaticSaveFinished(session) }
    let document = session?.document ?? store.originalDocument
    if !item.entry.id.isEmpty && DocumentTodo.entries(in: document).filter({ $0.id == item.entry.id }).count > 1 {
      throw BundleFailure("待办标识重复，无法安全转换。")
    }
    let entry = try resolveWorkspaceTodo(item, in: document, indexed: true)
    guard entry.text == item.entry.text else { throw BundleFailure("待办已更改，请刷新后重试。") }
    let original = document.node(at: entry.path)
    let inferredDay = isWorkspaceDiary(store.url) && DocumentTodo.isDatedDiary(store.url)
      ? String(store.url.lastPathComponent.prefix(10)) : ""
    let schedule = item.entry.schedule ?? entry.schedule ?? TodoSchedule(.object([
      "startDate": .string(inferredDay), "endDate": .string(inferredDay), "allDay": .bool(true)]))
    let prefix = schedule?.start.replacingOccurrences(of: "-", with: "") ?? ""
    var name = (prefix + (entry.text.isEmpty ? "待办" : entry.text))
      .replacingOccurrences(of: #"[<>:"/\\|?*\x00-\x1f]"#, with: "_", options: .regularExpression)
      .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    name = name.replacingOccurrences(of: #"[. ]+$"#, with: "", options: .regularExpression)
    if name.isEmpty { name = "未命名文档" }
    name = String(decoding: name.utf16.prefix(120), as: UTF16.self)
      .replacingOccurrences(of: #"[. ]+$"#, with: "", options: .regularExpression)
    if name.isEmpty { name = "待办" }
    if name.range(of: #"^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)"#, options: [.regularExpression,.caseInsensitive]) != nil { name = "_" + name }

    var task = original
    task["attrs"]["headingLevel"] = .number(1)
    task["attrs"]["calendarDiaryOwned"] = .bool(false)
    task["attrs"]["calendar"] = schedule?.calendarAttributes(diaryOwned: false) ?? .null
    let fm = FileManager.default
    let staging = workspace.appendingPathComponent(".todo-project-" + UUID().uuidString + ".kangaroo")
    let draft = try BundleStore.create(at: staging)
    defer { try? fm.removeItem(at: staging) }
    let savedSource = session?.isUntitled != true
    let copy = try store.copyTodoProjectResources(task, editorDocument: savedSource && session != nil && session === current ? document : nil,
      staged: session?.stagedTree ?? AssetTree(), includeBundleResources: savedSource, into: staging)
    let list: JSONValue = .object(["type": .string("taskList"), "attrs": .object([:]), "content": .array([copy])])
    let project: JSONValue = .object(["type": .string("doc"), "content": .array([list])])
    try draft.save(project, markdownStyle: .todoProject)
    var target: URL
    while true {
      target = uniqueWorkspaceTarget(workspace, stem: name, ext: "kangaroo")
      let protected = savedSource ? store.manifest["protectedAttachments"] : .null
      try draft.updateWorkspaceMetadata(title: target.deletingPathExtension().lastPathComponent, reseedIdentity: true,
        protectedAttachments: protected == .null ? nil : protected.array)
      do { try WorkspaceFiles.moveExclusive(staging, to: target); break }
      catch { if (try? fm.attributesOfItem(atPath: target.path)) == nil { throw error } }
    }
    do {
      func removing(_ live: JSONValue) throws -> JSONValue {
        let match = try resolveWorkspaceTodo(item, in: live, indexed: true)
        guard live.node(at: match.path) == original else { throw BundleFailure("原待办在转换期间发生变化。") }
        return try removingDocumentTodo(match, from: live, indexed: true)
      }
      if let session, session.isUntitled {
        let updated = try removing(session.document)
        change(updated, session: session, rerender: session === current, afterSelection: selection())
      } else { try persistTodoEdit(store: store, session: session, registerUndo: false, edit: removing) }
    } catch {
      throw BundleFailure("项目文档已创建，但无法移除原待办。请检查两处内容：" + error.localizedDescription)
    }
    if workspaceOrder.mode(workspace) == .manual, !(workspaceOrder.entries[workspace.path] ?? []).contains(target.path) {
      workspaceOrder.entries[workspace.path, default: []].append(target.path)
      saveWorkspaceOrder()
    }
    workspaceTodos.updated(target, document: project)
    reloadWorkspaceTree()
    refreshDocumentTodos()
    return target
  }
}
