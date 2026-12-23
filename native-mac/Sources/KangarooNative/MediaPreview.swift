import AVKit
import AppKit
import KangarooCore
import PDFKit
import Quartz
import UniformTypeIdentifiers

private final class NativePreviewItem: NSObject, QLPreviewItem {
  let previewItemURL: URL?
  let previewItemTitle: String?
  init(url: URL, title: String) {
    previewItemURL = url
    previewItemTitle = title
  }
}

final class MediaPreviewController: NSWindowController, NSWindowDelegate {
  let session: Session
  let url: URL
  var pdfView: PDFView?
  var playerView: AVPlayerView?
  var quickLookView: QLPreviewView?
  let pageLabel = NSTextField(labelWithString: "")
  private var unlockButton: NSButton?
  private var pageObserver: NSObjectProtocol?
  var onClose: (() -> Void)?

  init(url: URL, title: String, session: Session) throws {
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw BundleFailure("附件文件已移动或丢失。")
    }
    self.session = session
    self.url = url
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 720),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
    )
    super.init(window: window)
    window.title = title
    window.minSize = NSSize(width: 480, height: 360)
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.center()
    let root = NSView()
    let bar = NSStackView()
    root.wantsLayer = true
    root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    window.contentView = root
    bar.orientation = .horizontal
    bar.spacing = 10
    bar.edgeInsets = NSEdgeInsets(top: 7, left: 12, bottom: 7, right: 12)
    bar.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(bar)
    func button(_ title: String, _ action: Selector) {
      let button = NSButton(title: title, target: self, action: action)
      button.bezelStyle = .recessed
      bar.addArrangedSubview(button)
    }
    let type = UTType(filenameExtension: url.pathExtension)
    let content: NSView
    if type?.conforms(to: .pdf) == true {
      guard let document = PDFDocument(url: url) else { throw BundleFailure("无法读取这个 PDF 文件。") }
      let view = PDFView()
      view.document = document
      view.autoScales = true
      view.displayMode = .singlePageContinuous
      view.displayDirection = .vertical
      view.displaysPageBreaks = true
      pdfView = view
      content = view
      button("上一页", #selector(previousPage))
      button("下一页", #selector(nextPage))
      pageLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
      bar.addArrangedSubview(pageLabel)
      button("−", #selector(zoomOut))
      button("＋", #selector(zoomIn))
      button("适合页面", #selector(fitPage))
      pageObserver = NotificationCenter.default.addObserver(
        forName: .PDFViewPageChanged, object: view, queue: .main
      ) { [weak self] _ in self?.refreshPage() }
      refreshPage()
      if document.isLocked {
        let unlock = NSButton(title: NativeLanguage.text("解锁 PDF…"), target: self, action: #selector(unlockDocument))
        unlock.bezelStyle = .recessed
        bar.addArrangedSubview(unlock)
        unlockButton = unlock
        pageLabel.stringValue = NativeLanguage.text("已加密")
      }
    } else if type?.conforms(to: .movie) == true || type?.conforms(to: .audio) == true {
      let view = AVPlayerView()
      view.player = AVPlayer(url: url)
      view.controlsStyle = .floating
      view.showsFullScreenToggleButton = true
      view.showsSharingServiceButton = false
      playerView = view
      content = view
    } else {
      guard let view = QLPreviewView(frame: .zero, style: .normal) else {
        throw BundleFailure("无法创建系统预览。")
      }
      view.autostarts = false
      view.shouldCloseWithWindow = true
      view.previewItem = NativePreviewItem(url: url, title: title)
      quickLookView = view
      content = view
    }
    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    bar.addArrangedSubview(spacer)
    button("在系统应用中打开 ↗", #selector(openSystem))
    content.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(content)
    NSLayoutConstraint.activate([
      bar.topAnchor.constraint(equalTo: root.topAnchor),
      bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      bar.heightAnchor.constraint(equalToConstant: 44),
      content.topAnchor.constraint(equalTo: bar.bottomAnchor),
      content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
    ])
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  override func showWindow(_ sender: Any?) {
    super.showWindow(sender)
    window?.contentView?.layoutSubtreeIfNeeded()
    fitPage()
  }
  deinit {
    if let pageObserver { NotificationCenter.default.removeObserver(pageObserver) }
    playerView?.player?.pause()
  }
  func windowWillClose(_ notification: Notification) {
    playerView?.player?.pause()
    playerView?.player = nil
    pdfView?.document = nil
    quickLookView?.close()
    onClose?()
  }
  @objc func previousPage() {
    pdfView?.goToPreviousPage(nil)
    refreshPage()
  }
  @objc func nextPage() {
    pdfView?.goToNextPage(nil)
    refreshPage()
  }
  @objc func zoomIn() { pdfView?.zoomIn(nil) }
  @objc func zoomOut() { pdfView?.zoomOut(nil) }
  @objc func fitPage() {
    guard let view = pdfView else { return }
    view.layoutDocumentView()
    view.autoScales = true
    if view.scaleFactorForSizeToFit > 0 { view.scaleFactor = view.scaleFactorForSizeToFit }
  }
  @objc func openSystem() { NSWorkspace.shared.open(url) }
  @objc func unlockDocument() {
    let alert = NSAlert()
    alert.messageText = NativeLanguage.text("输入密码以预览 PDF")
    let password = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    password.placeholderString = NativeLanguage.text("密码")
    alert.accessoryView = password
    alert.addButton(withTitle: NativeLanguage.text("解锁"))
    alert.addButton(withTitle: NativeLanguage.text("取消"))
    alert.window.initialFirstResponder = password
    if alert.runModal() == .alertFirstButtonReturn, !unlockPDF(password.stringValue) {
      pageLabel.stringValue = NativeLanguage.text("密码不正确")
    }
  }
  @discardableResult func unlockPDF(_ password: String) -> Bool {
    guard let document = pdfView?.document, document.unlock(withPassword: password) else {
      return false
    }
    unlockButton?.isHidden = true
    fitPage()
    refreshPage()
    return true
  }
  func refreshPage() {
    guard let document = pdfView?.document, let page = pdfView?.currentPage else { return }
    pageLabel.stringValue = "\(document.index(for: page) + 1) / \(document.pageCount)"
  }
}

extension NativeApp {
  func previewAsset(_ reference: String, title: String, session: Session) {
    do {
      let url = try linkedMediaURL(reference, session: session)
      if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
        try dispatchLinkSystemAction(.open(url))
        return
      }
      let controller = try MediaPreviewController(url: url, title: title, session: session)
      mediaPreview?.close()
      mediaPreview = controller
      controller.onClose = { [weak self, weak controller] in
        if self?.mediaPreview === controller { self?.mediaPreview = nil }
      }
      controller.showWindow(nil)
    } catch { show(error) }
  }
}
