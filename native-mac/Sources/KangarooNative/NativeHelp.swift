import AppKit

/// Built-in, offline help. Diagnostic text is intentionally an allowlist,
/// never an export of defaults, file paths, document names or log messages.
final class NativeHelpPanel: NSWindowController {
  let sections = NSSegmentedControl(labels: ["", "", ""], trackingMode: .selectOne, target: nil, action: nil)
  let content = NSTextView()
  let copyInfo = NSButton(title: "", target: nil, action: nil)
  private let licenses = NSButton(title: "", target: nil, action: nil)
  private let product = NSTextField(labelWithString: "Kangaroo Native " + NativeRuntime.version)
  private let scroll = NSScrollView()
  private var english: Bool { NativeLanguage.current == "en" }
  private var licenseFolder: URL? {
    guard let url = Bundle.main.resourceURL?.appendingPathComponent("ThirdParty"),
      FileManager.default.fileExists(atPath: url.path) else { return nil }
    return url
  }
  var diagnosticText: String {
    #if arch(arm64)
    let architecture = "arm64"
    #else
    let architecture = "x86_64"
    #endif
    let v = ProcessInfo.processInfo.operatingSystemVersion
    return ["Kangaroo Native " + NativeRuntime.version,
      "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) (\(architecture))",
      "Language " + (english ? "en" : "zh")].joined(separator: "\n")
  }

  init() {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 470),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    panel.minSize = NSSize(width: 505, height: 340)
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    super.init(window: panel)
    guard let root = panel.contentView else { return }
    panel.center()
    sections.target = self
    sections.action = #selector(switchPage)
    sections.selectedSegment = 0
    sections.segmentStyle = .rounded
    copyInfo.target = self
    copyInfo.action = #selector(copySystemInfo)
    licenses.target = self
    licenses.action = #selector(openLicenses)
    product.font = .systemFont(ofSize: 11)
    product.textColor = .secondaryLabelColor
    let actions = NSStackView(views: [licenses, copyInfo])
    actions.orientation = .horizontal
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    scroll.documentView = content
    content.isEditable = false
    content.isSelectable = true
    content.drawsBackground = false
    content.textContainerInset = NSSize(width: 2, height: 4)
    content.isVerticallyResizable = true
    content.isHorizontallyResizable = false
    content.textContainer?.widthTracksTextView = true
    content.autoresizingMask = [.width]
    for view in [sections, scroll, actions, product] as [NSView] {
      root.addSubview(view)
      view.translatesAutoresizingMaskIntoConstraints = false
    }
    NSLayoutConstraint.activate([
      sections.topAnchor.constraint(equalTo: root.topAnchor, constant: 15),
      sections.centerXAnchor.constraint(equalTo: root.centerXAnchor),
      scroll.topAnchor.constraint(equalTo: sections.bottomAnchor, constant: 15),
      scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 23),
      scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -23),
      actions.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
      actions.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -21),
      actions.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -17),
      product.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 5),
      product.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -6),
      product.centerYAnchor.constraint(equalTo: actions.centerYAnchor)
    ])
    panel.initialFirstResponder = sections
    updateLanguage()
  }

  required init?(coder: NSCoder) { nil }

  func updateLanguage() {
    window?.title = english ? "Kangaroo Help" : "Kangaroo 使用帮助"
    let names = english ? ["Shortcuts", "Saving and Recovery", "Privacy and Support"] : ["常用快捷键", "保存与恢复", "隐私与支持"]
    for (index, name) in names.enumerated() { sections.setLabel(name, forSegment: index) }
    sections.setAccessibilityLabel(english ? "Help topics" : "帮助主题")
    licenses.title = english ? "Licenses" : "开源许可"
    licenses.isHidden = licenseFolder == nil
    switchPage()
  }

  func open(_ index: Int) {
    sections.selectedSegment = index
    switchPage()
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    window?.makeFirstResponder(sections)
  }

  @objc func switchPage() {
    let en = english
    copyInfo.title = en ? "Copy System Info" : "复制系统信息"
    let result = NSMutableAttributedString()
    func row(_ title: String, _ body: String, shortcut: Bool = false) {
      let heading = NSMutableParagraphStyle()
      heading.paragraphSpacingBefore = result.length == 0 ? 0 : 12
      heading.paragraphSpacing = 5
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineSpacing = 3
      paragraph.tabStops = [NSTextTab(textAlignment: .left, location: 112)]
      if shortcut { paragraph.headIndent = 112 }
      result.append(NSAttributedString(string: title + "\n", attributes: [
        .font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.labelColor,
        .paragraphStyle: heading]))
      result.append(NSAttributedString(string: body + "\n", attributes: [
        .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]))
    }
    switch sections.selectedSegment {
    case 0:
      row(en ? "Documents" : "文档",
        en ? "⌘ N\tNew document\n⌘ O\tOpen a document\n⇧ ⌘ O\tOpen a workspace\n⌘ S\tSave\n⇧ ⌘ S\tSave As"
           : "⌘ N\t新建文档\n⌘ O\t打开文档\n⇧ ⌘ O\t打开工作空间\n⌘ S\t保存\n⇧ ⌘ S\t另存为", shortcut: true)
      row(en ? "Find and switch" : "查找与切换",
        en ? "⌘ P\tQuick Open by name, pinyin or path\n⌘ F\tSearch a document or workspace\n⌥ ⌘ F\tFind and replace in this note\n⌘ G / ⇧ ⌘ G\tNext or previous match"
           : "⌘ P\t按名称、拼音或路径快速打开\n⌘ F\t搜索文档或工作空间\n⌥ ⌘ F\t在当前笔记中查找和替换\n⌘ G / ⇧ ⌘ G\t下一个或上一个匹配", shortcut: true)
      row(en ? "Tabs and writing" : "标签与写作",
        en ? "⇧ ⌘ D\tEnter or leave Writing Focus\n⌃ Tab / ⌃ ⇧ Tab\tNext or previous tab\n⌘ W\tClose tab\n⇧ ⌘ T\tReopen a closed document\nF6 / ⇧ F6\tMove between panes"
           : "⇧ ⌘ D\t进入或退出专注写作\n⌃ Tab / ⌃ ⇧ Tab\t下一个或上一个标签\n⌘ W\t关闭当前标签\n⇧ ⌘ T\t重新打开关闭的文档\nF6 / ⇧ F6\t在窗口区域之间移动", shortcut: true)
      row(en ? "Editing" : "编辑",
        en ? "⌘ B / I / U\tBold, italic or underline\n⌘ Z / ⇧ ⌘ Z\tUndo or redo\n⌘ ,\tSettings"
           : "⌘ B / I / U\t加粗、斜体或下划线\n⌘ Z / ⇧ ⌘ Z\t撤销或重做\n⌘ ,\t设置", shortcut: true)
    case 1:
      row(en ? "Save your work" : "保存笔记",
        en ? "Choose a location with ⌘S. Changes to saved notes are saved automatically after a pause, even when you switch tabs. Markdown edits update the original file."
           : "首次按 ⌘S 选择保存位置。已保存的笔记在暂停输入后自动写入，切换标签也会继续保存。直接编辑 Markdown 时会更新原文件。")
      row(en ? "Compare with Disk" : "比较磁盘版本",
        en ? "When another device changes the file, use File → Compare with Disk. With unsaved edits, a new local copy keeps your changes before loading the disk version."
           : "另一台设备改写笔记时，选择“文件 → 比较磁盘版本”。如果本地仍有修改，先保存独立副本，再载入磁盘版本。")
      row(en ? "Local search index" : "本机搜索索引",
        en ? "The search sidebar lets you opt in to saving text locally without separate encryption for faster searches after restarting. Turn the index off there to clear it."
           : "在搜索侧栏可选择开启本机索引，以加快重启后的检索。缓存的正文未单独加密。在同一位置关闭索引并清除缓存。")
      row(en ? "Take a Markdown copy" : "导出 Markdown 副本",
        en ? "File → Export Markdown creates a new folder with the note and its referenced local resources. Keep the folder together. Remote links stay online. Complex tables and calendar settings may lose detail."
           : "选择“文件 → 导出为 Markdown…”，将生成包含正文和引用的本地资源的新文件夹。移动时请保留整个文件夹。远程链接仍需联网，复杂表格和日历设置可能无法完整保留。")
      row(en ? "After an interruption" : "意外退出后",
        en ? "Unsaved edits reopen as separate drafts. Check the last few lines and save a new copy. Retrieve attachments stored only in the original from that file. Recent or uncommitted input may be missing. Keep independent backups."
           : "未保存的修改会作为独立草稿打开。请核对最后几段文字，另存为新副本。只在原件里的附件需要从原件取回。最近的修改和未提交的输入可能没有写入，请另行备份重要笔记。")
      row(en ? "When another app changes a file" : "其他应用修改了文件",
        en ? "Save your edits to a new location. Compare that copy with the original before replacing anything. Reconnect an offline drive to recover missing attachments."
           : "先将当前修改另存到新位置，再与磁盘上的版本比对。外接盘离线时请先重新连接，以便取回原附件。")
      row(en ? "Trouble starting the app" : "启动遇到问题",
        en ? "Quit and hold Shift while launching. Safe Mode uses temporary settings and skips the workspace, pins and drafts until the next normal launch. Files you open still autosave and get recovery copies."
           : "退出后按住 Shift 启动，使用临时设置，本次跳过工作空间、固定标签和草稿恢复。原有草稿会保留。手动打开的笔记仍会自动保存并备份修改。")
      row(en ? "Restore deleted items" : "找回删除的内容",
        en ? "Open File → Recycle Bin in the original workspace. Check automatic cleanup under Settings."
           : "在原工作空间选择“文件 → 回收站”恢复项目。“设置 → 回收站”可查看自动清理期限。")
    default:
      row(en ? "Local data" : "本机数据",
        en ? "Recovery data stays in your account’s Application Support folder without additional encryption. After a normal launch, clear the history on the welcome screen or under File → Open Recent. This clears recent documents and closed tabs while keeping your files."
           : "恢复数据保存在本机账户的 Application Support 目录，未另行加密。正常启动后，从欢迎页或“文件 → 打开最近使用的文档”中清除历史记录，会清除最近文档和已关闭标签的记录，保留所有笔记文件。")
      row(en ? "External content" : "外部内容",
        en ? "Online images load automatically and contact their host. Other remote media load on request. Files in a synced folder may be uploaded by its sync provider."
           : "在线图片会自动加载并访问图片所在网站。其他远程媒体在手动预览时联网。保存到同步目录的文件可能由同步软件上传。")
      row(en ? "Reporting a problem" : "反馈问题",
        en ? "Describe what happened and how to repeat it. Remove sensitive information from screenshots. The copy button puts only the following text on the clipboard."
           : "请描述出错前的操作和实际结果。分享截图前请遮挡敏感信息。下方按钮只会将以下文字复制到剪贴板。")
      row(en ? "System information" : "系统信息", diagnosticText)
    }
    content.textStorage?.setAttributedString(result)
    content.setAccessibilityLabel(sections.label(forSegment: sections.selectedSegment))
    content.setSelectedRange(NSRange(location: 0, length: 0))
    content.scrollToBeginningOfDocument(nil)
  }

  @objc func copySystemInfo() {
    let board = NSPasteboard.editorClipboard
    board.clearContents()
    let success = board.setString(diagnosticText, forType: .string)
    copyInfo.title = success ? (english ? "Copied" : "已复制") : (english ? "Copy Failed" : "复制失败")
  }

  @objc private func openLicenses() {
    if let licenseFolder { NSWorkspace.shared.open(licenseFolder) }
  }
}

extension NativeApp {
  private func presentHelp(_ index: Int) {
    if helpPanel == nil { helpPanel = NativeHelpPanel() }
    helpPanel?.open(index)
  }
  @objc func showNativeHelp() { presentHelp(0) }
  @objc func showRecoveryHelp() { presentHelp(1) }
  @objc func showSupportHelp() { presentHelp(2) }
}
