import Foundation
import KangarooCore

/// Read only the live files named by Chromium's LevelDB manifest. Opening the old
/// database with a writer would take a lock and replay its journals in place.
enum LegacyLocalStorage {
  private static var invalid: BundleFailure {
    BundleFailure("旧版设置不完整、已损坏或格式不兼容。请退出旧版后重试。")
  }

  private struct Cursor {
    var bytes: ArraySlice<UInt8>
    mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
      guard n >= 0, n <= bytes.count else { throw invalid }
      let result = bytes.prefix(n)
      bytes = bytes.dropFirst(n)
      return result
    }
    mutating func fixed(_ n: Int) throws -> Int {
      try take(n).reversed().reduce(0) { ($0 << 8) | Int($1) }
    }
    mutating func integer() throws -> Int {
      var value = 0
      for shift in stride(from: 0, through: 56, by: 7) {
        let b = try fixed(1)
        value |= (b & 127) << shift
        if b < 128 { return value }
      }
      throw invalid
    }
    mutating func field() throws -> ArraySlice<UInt8> {
      let size = try integer()
      return try take(size)
    }
    mutating func snappy() throws -> [UInt8] {
      let size = try integer()
      guard size <= 16 << 20 else { throw invalid }
      var output = [UInt8]()
      output.reserveCapacity(size)
      while !bytes.isEmpty {
        let tag = try fixed(1), kind = tag & 3
        if kind == 0 {
          var length = tag >> 2
          if length >= 60 { length = try fixed(length - 59) }
          guard length < size - output.count else { throw invalid }
          output.append(contentsOf: try take(length + 1))
        } else {
          let count = kind == 1 ? 4 + ((tag >> 2) & 7) : (tag >> 2) + 1
          let offset = try fixed(1 << (kind - 1)) + (kind == 1 ? (tag & 224) << 3 : 0)
          guard offset > 0, offset <= output.count, count <= size - output.count else { throw invalid }
          for _ in 0..<count { output.append(output[output.count - offset]) }
        }
      }
      guard output.count == size else { throw invalid }
      return output
    }
  }

  private static let crcTable: [UInt32] = (0..<256).map { b in
    (0..<8).reduce(UInt32(b)) { c, _ in (c >> 1) ^ (c & 1 == 1 ? 0x82f63b78 : 0) }
  }
  private static func verify(_ bytes: ArraySlice<UInt8>, _ stored: Int) throws {
    var crc = UInt32.max
    for b in bytes { crc = crcTable[Int((crc ^ UInt32(b)) & 255)] ^ (crc >> 8) }
    crc = ~crc
    guard ((crc >> 15) | (crc << 17)) &+ 0xa282ead8 == UInt32(stored) else { throw invalid }
  }

  private static func journal(_ data: [UInt8], _ receive: (inout Cursor) throws -> Void) throws {
    var input = Cursor(bytes: data[...]), fragment = [UInt8]()
    while !input.bytes.isEmpty {
      let left = 32768 - input.bytes.startIndex % 32768
      if left < 7 {
        guard try input.take(left).allSatisfy({ $0 == 0 }) else { throw invalid }
        continue
      }
      let checksum = try input.fixed(4), length = try input.fixed(2)
      guard length + 7 <= left else { throw invalid }
      let part = try input.take(length + 1)
      try verify(part, checksum)
      guard let type = part.first, (1...4).contains(type),
        (type <= 2) == fragment.isEmpty else { throw invalid }
      fragment.append(contentsOf: part.dropFirst())
      if type == 1 || type == 4 {
        var record = Cursor(bytes: fragment[...])
        try receive(&record)
        guard record.bytes.isEmpty else { throw invalid }
        fragment = []
      }
    }
    guard fragment.isEmpty else { throw invalid }
  }

  private static func table(_ file: [UInt8], _ receive: ([UInt8], ArraySlice<UInt8>, Int) throws -> Void) throws {
    guard file.count >= 48, file.suffix(8).elementsEqual([0x57,0xfb,0x80,0x8b,0x24,0x75,0x47,0xdb])
    else { throw invalid }
    var footer = Cursor(bytes: file.suffix(48))
    _ = try footer.integer()
    _ = try footer.integer()
    var budget = 64 << 20
    func entries(_ handle: inout Cursor, _ visit: ([UInt8], ArraySlice<UInt8>) throws -> Void) throws {
      let offset = try handle.integer(), length = try handle.integer()
      guard offset <= file.count - 53, length <= file.count - 53 - offset else { throw invalid }
      let bytes = file[offset..<(offset + length + 1)]
      var trailer = Cursor(bytes: file.suffix(from: offset + length + 1))
      try verify(bytes, trailer.fixed(4))
      var packed = Cursor(bytes: bytes.dropLast())
      guard bytes.last == 0 || bytes.last == 1 else { throw invalid }
      let block = try bytes.last == 1 ? packed.snappy()[...] : packed.bytes
      budget -= block.count
      guard budget >= 0 else { throw invalid }
      var end = Cursor(bytes: block.suffix(4))
      let skip = try (end.fixed(4) + 1) * 4
      guard skip <= block.count else { throw invalid }
      var input = Cursor(bytes: block.dropLast(skip)), key = [UInt8]()
      while !input.bytes.isEmpty {
        let shared = try input.integer(), suffix = try input.integer(), length = try input.integer()
        guard shared <= key.count, suffix <= (1 << 20) - shared else { throw invalid }
        key.removeLast(key.count - shared)
        key.append(contentsOf: try input.take(suffix))
        try visit(key, input.take(length))
      }
    }
    try entries(&footer) { _, value in
      var handle = Cursor(bytes: value)
      try entries(&handle) { key, data in
        var tag = Cursor(bytes: key.suffix(8))
        let info = try tag.fixed(8)
        guard info >= 0, info & 255 <= 1 else { throw invalid }
        if key.count <= 256 { try receive(Array(key.dropLast(8)), data, info) }
      }
    }
  }

  static func read(_ directory: URL, keys: Set<String>) throws -> [String: String] {
    var remaining = 64 << 20
    func load(_ name: String) throws -> [UInt8] {
      let url = directory.appendingPathComponent(name)
      let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
      guard values.isRegularFile == true, values.isSymbolicLink != true,
        let size = values.fileSize, size <= remaining else { throw invalid }
      remaining -= size
      let data = try Data(contentsOf: url)
      guard data.count == size else { throw invalid }
      return Array(data)
    }
    let current = try load("CURRENT")
    let name = String(decoding: current, as: UTF8.self).trimmingCharacters(in: .newlines)
    guard name.range(of: #"^MANIFEST-[0-9]+$"#, options: .regularExpression) != nil else { throw invalid }
    let manifest = try load(name)
    var log = 0, previous = 0, tables: [Int: Int] = [:]
    try journal(manifest) { input in
      while !input.bytes.isEmpty {
        switch try input.integer() {
        case 1:
          guard try input.field().elementsEqual("leveldb.BytewiseComparator".utf8) else { throw invalid }
        case 2: log = try input.integer()
        case 3, 4: _ = try input.integer()
        case 5: _ = try input.integer(); _ = try input.field()
        case 6: _ = try input.integer(); tables[try input.integer()] = nil
        case 7:
          _ = try input.integer()
          let id = try input.integer()
          tables[id] = try input.integer()
          _ = try input.field(); _ = try input.field()
        case 9: previous = try input.integer()
        default: throw invalid
        }
      }
    }
    var latest = [String: Int](), result = [String: String]()
    let prefix = Array("_file://\0\u{1}".utf8)
    func receive(_ key: [UInt8], _ bytes: ArraySlice<UInt8>, _ tag: Int) throws {
      guard key.starts(with: prefix), let name = String(bytes: key.dropFirst(prefix.count), encoding: .utf8),
        keys.contains(name), tag > latest[name, default: -1] else { return }
      latest[name] = tag
      if tag & 1 == 0 { result[name] = nil; return }
      guard let marker = bytes.first, marker <= 1, bytes.count <= 10 << 20,
        let value = String(bytes: bytes.dropFirst(), encoding: marker == 1 ? .isoLatin1 : .utf16LittleEndian)
      else { throw invalid }
      result[name] = value
    }
    for (id, size) in tables {
      let bytes = try load(String(format: "%06lld.ldb", id))
      guard bytes.count == size else { throw invalid }
      try table(bytes, receive)
    }
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    for file in names where file.range(of: #"^[0-9]+\.log$"#, options: .regularExpression) != nil {
      guard let id = Int(file.dropLast(4)), id >= log || id == previous else { continue }
      try journal(load(file)) { input in
        let sequence = try input.fixed(8), count = try input.fixed(4)
        guard sequence >= 0, sequence <= (Int.max >> 8) - count else { throw invalid }
        for index in 0..<count {
          let kind = try input.fixed(1), key = try input.field()
          guard kind <= 1 else { throw invalid }
          let value = try kind == 1 ? input.field() : []
          if key.count <= 256 { try receive(Array(key), value, ((sequence + index) << 8) | kind) }
        }
      }
    }
    guard try load("CURRENT") == current, try load(name) == manifest else { throw invalid }
    return result
  }
}
