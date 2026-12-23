import AppKit
import PDFKit

struct MediaThumbnail {
  let image: NSImage?
  let aspect: CGFloat
  let message: String?
}

enum MediaThumbnails {
  private final class CachedPDF {
    let thumbnail: MediaThumbnail
    init(_ thumbnail: MediaThumbnail) { self.thumbnail = thumbnail }
  }

  private static let queue: OperationQueue = {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 2
    queue.qualityOfService = .userInitiated
    return queue
  }()
  private static let cache: NSCache<NSString, CachedPDF> = {
    let cache = NSCache<NSString, CachedPDF>()
    cache.totalCostLimit = 64 * 1024 * 1024
    return cache
  }()
  @discardableResult static func pdf(
    _ url: URL, width: CGFloat, completion: @escaping (MediaThumbnail) -> Void
  ) -> Operation? {
    let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
    let pixels = max(320, min(3200, Int(ceil(width / 128) * 256)))
    let key = "\(url.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values?.fileSize ?? 0)|\(pixels)" as NSString
    if let cached = cache.object(forKey: key) {
      // The view is already on the main thread. Install the cached result
      // before its first frame so a rebuilt card never shows a loading frame.
      completion(cached.thumbnail)
      return nil
    }
    let operation = BlockOperation()
    operation.addExecutionBlock { [weak operation] in
      guard operation?.isCancelled == false else { return }
      let result: MediaThumbnail = autoreleasepool {
        if let cached = cache.object(forKey: key) { return cached.thumbnail }
        guard let document = PDFDocument(url: url) else {
          return MediaThumbnail(image: nil, aspect: 1 / 1.4142, message: "无法读取 PDF；可尝试在系统应用中打开")
        }
        guard !document.isLocked else {
          return MediaThumbnail(image: nil, aspect: 1 / 1.4142, message: "PDF 已加密，双击解锁预览")
        }
        guard let page = document.page(at: 0) else {
          return MediaThumbnail(image: nil, aspect: 1 / 1.4142, message: "PDF 没有可预览的页面")
        }
        var size = page.bounds(for: .cropBox).size
        if abs(page.rotation) % 180 == 90 { size = NSSize(width: size.height, height: size.width) }
        let aspect = max(0.1, min(10, size.width / max(1, size.height)))
        let renderWidth = min(CGFloat(pixels), 4096 * aspect)
        let image = page.thumbnail(
          of: NSSize(width: renderWidth, height: renderWidth / aspect), for: .cropBox)
        let thumbnail = MediaThumbnail(image: image, aspect: aspect, message: nil)
        cache.setObject(CachedPDF(thumbnail), forKey: key, cost: Int(renderWidth * renderWidth / aspect) * 4)
        return thumbnail
      }
      guard operation?.isCancelled == false else { return }
      DispatchQueue.main.async { [weak operation] in
        guard operation?.isCancelled == false else { return }
        completion(result)
      }
    }
    queue.addOperation(operation)
    return operation
  }
}
