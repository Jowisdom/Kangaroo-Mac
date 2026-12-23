import AppKit
import ImageIO
import KangarooCore
import UniformTypeIdentifiers

/// Previews use temporary files with generated names, never note attachments.
final class RemoteMedia: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  static let limit = 32 * 1024 * 1024
  private var bytes = Data()
  private var failure: Error?
  private var task: URLSessionDataTask?
  private let completion: (Result<Data, Error>) -> Void

  static func address(_ value: String) -> URL? {
    DocumentAssets.remoteURL(value)
  }
  init(_ url: URL, configuration: URLSessionConfiguration = .ephemeral, completion: @escaping (Result<Data, Error>) -> Void) {
    self.completion = completion
    super.init()
    let config = configuration
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForResource = 60
    let session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
    task = session.dataTask(with: url)
    task?.resume()
    session.finishTasksAndInvalidate()
  }
  func cancel() { task?.cancel() }
  func urlSession(_ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void) {
    guard let url = request.url, Self.address(url.absoluteString) != nil,
      task.originalRequest?.url?.scheme != "https" || url.scheme == "https"
    else { completionHandler(nil); return }
    completionHandler(request)
  }
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
      response.expectedContentLength <= Self.limit else {
      failure = BundleFailure("远程文件不可用或超过 32 MB。")
      completionHandler(.cancel)
      return
    }
    completionHandler(.allow)
  }
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard data.count <= Self.limit - bytes.count else {
      failure = BundleFailure("远程文件超过 32 MB。")
      dataTask.cancel()
      return
    }
    bytes.append(data)
  }
  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    self.task = nil
    if let error = failure ?? error { completion(.failure(error)) }
    else { completion(.success(bytes)) }
  }

  static func store(_ data: Data, for reference: String, nodeType: String, session: Session) throws {
    guard let url = address(reference), data.count <= limit, !data.isEmpty else { throw URLError(.badURL) }
    let ext: String
    if nodeType == "image" {
      guard let source = CGImageSourceCreateWithData(data as CFData, nil),
        let raw = CGImageSourceGetType(source), let type = UTType(raw as String),
        type.conforms(to: .image), let suffix = type.preferredFilenameExtension,
        let attrs = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let w = attrs[kCGImagePropertyPixelWidth] as? Int, let h = attrs[kCGImagePropertyPixelHeight] as? Int,
        w > 0, h > 0, w <= 50_000_000 / h
      else { throw BundleFailure("无法预览此图片。") }
      ext = suffix
    } else if nodeType == "kangarooPdf", data.starts(with: "%PDF-".utf8) {
      ext = "pdf"
    } else if ["mp4","mov","m4v","mp3","wav","m4a","aiff","aac","caf"].contains(url.pathExtension.lowercased()),
      ["kangarooVideo","kangarooAttachment"].contains(nodeType) {
      ext = url.pathExtension.lowercased()
    } else { throw BundleFailure("此远程文件请在浏览器中打开。") }
    let folder = session.previewDirectory.appendingPathComponent("web")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let target = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    try data.write(to: target, options: .atomic)
    session.remotePreviews[reference] = target
  }
}

extension NativeApp {
  func configureWebPreview(_ card: NativeMediaCard, url: URL, reference: String, session: Session) {
    let en = NativeLanguage.current == "en"
    card.isRemote = true
    card.openButton.isEnabled = true
    card.onSystemOpen = { [weak self] in
      do { try self?.dispatchLinkSystemAction(.open(url)) } catch { self?.show(error) }
    }
    guard card.url == nil else { return }
    card.messageLabel.toolTip = url.absoluteString
    card.detailLabel.stringValue = url.host ?? ""
    if card.isImage {
      let preview = card.onOpen
      card.messageLabel.alignment = .left
      card.messageLabel.lineBreakMode = .byTruncatingMiddle
      card.openButton.title = en ? "Retry" : "重新加载"
      card.openButton.action = #selector(NativeMediaCard.openPreview)
      card.openButton.isBordered = true
      card.openButton.bezelStyle = .rounded
      card.openButton.setAccessibilityLabel(card.openButton.title + " · " + (url.host ?? ""))
      card.setRemoteImageStatus(url, error: session.remoteImageErrors[reference])
      card.onOpen = { [weak self, weak session, weak card] in
        guard let self, let session, let card, self.current === session else { return }
        if card.url != nil { preview?(); return }
        session.remoteImageErrors.removeValue(forKey: reference)
        for item in self.mediaViews where item.isImage && item.url == nil && item.node["attrs"]["src"].string == reference {
          item.setRemoteImageStatus(url, error: nil)
        }
        self.loadRemoteImage(card, session: session)
      }
      return
    }

    let hint = en ? "Double-click to load from " : "双击加载远程媒体 · "
    card.messageLabel.stringValue = hint + (url.host ?? "")
    card.onOpen = { [weak self, weak card, weak session] in
      guard let self, let card, let session, self.current === session, card.remoteDownload == nil else { return }
      card.messageLabel.stringValue = en ? "Loading…" : "正在加载…"
      card.remoteDownload = RemoteMedia(url) { [weak self, weak card, weak session] result in
        guard let self, let card, let session, self.current === session,
          self.mediaViews.contains(where: { $0 === card }) else { return }
        card.remoteDownload = nil
        do {
          try RemoteMedia.store(result.get(), for: reference, nodeType: card.node.type, session: session)
          self.captureTabState()
          self.render()
          self.restoreTabState()
        } catch {
          card.messageLabel.stringValue = en ? "Could not load. Double-click to retry." : "加载失败，双击重试"
          card.messageLabel.toolTip = error.localizedDescription
          card.detailLabel.stringValue = card.messageLabel.stringValue
        }
      }
    }
  }

  // Downloads belong to the note, not a transient card. Rebuilds and duplicate
  // URLs share a request. A completed request never re-renders the editor.
  func loadRemoteImage(_ card: NativeMediaCard, session: Session) {
    let reference = card.node["attrs"]["src"].string
    guard current === session, card.needsRemoteImage, session.remoteImageLoads.count < 4,
      session.remoteImageLoads[reference] == nil, let url = RemoteMedia.address(reference) else { return }
    let configuration = URLSessionConfiguration.ephemeral
    #if !KANGAROO_DISTRIBUTION
    if NativeRuntime.checking { configureImageCheck(configuration, url: url) }
    #endif
    session.remoteImageLoads[reference] = RemoteMedia(url, configuration: configuration) { [weak self, weak session] result in
      guard let self, let session, session.remoteImageLoads.removeValue(forKey: reference) != nil else { return }
      defer { if self.current === session { self.scheduleViewportRefresh() } }
      let cards = self.current === session ? self.mediaViews.filter {
        $0.isImage && $0.url == nil && $0.node["attrs"]["src"].string == reference
      } : []
      do {
        let data = try result.get()
        try RemoteMedia.store(data, for: reference, nodeType: "image", session: session)
        guard let file = session.remotePreviews[reference], let image = NSImage(contentsOf: file) else {
          session.remotePreviews.removeValue(forKey: reference)
          throw BundleFailure("无法预览此图片。")
        }
        for item in cards { item.showRemoteImage(file, image: image) }
      } catch {
        session.remoteImageErrors[reference] = error.localizedDescription
        for item in cards { item.setRemoteImageStatus(url, error: error.localizedDescription) }
      }
    }
  }
}

private extension NativeMediaCard {
  func setRemoteImageStatus(_ url: URL, error: String?) {
    let en = NativeLanguage.current == "en"
    let state = error == nil ? (en ? "Loading…" : "正在加载…") : (en ? "Failed" : "加载失败")
    messageLabel.stringValue = state + " · " + (url.host ?? "")
    messageLabel.toolTip = error ?? url.absoluteString
    openButton.isEnabled = error != nil
    openButton.isHidden = error == nil
    needsLayout = true
  }
}
