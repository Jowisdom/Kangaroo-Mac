import CryptoKit
import Darwin
import Foundation
import NativeSQLite

/// Optional, disposable, local-only cache. Never used as a source of files.
/// All I/O, including erasure, runs off the main thread. A revoked instance
/// cannot reopen the database, even from a delayed or disconnected worker.
public final class SearchIndexStore {
  public enum Failure: Error { case unavailable, capacity, corrupt }
  public static let maximumEntryBytes = 2 * 1024 * 1024
  private let queue = DispatchQueue(label: "Kangaroo.search-cache")
  private let directory: URL
  private let byteLimit: Int
  private let authorized: () -> Bool
  private var file: URL { directory.appendingPathComponent("search.sqlite3") }
  private var handle: OpaquePointer?
  private var databaseIdentity: (dev_t, UInt64)?
  private var generation = UUID()
  private var revoked = false

  public init(directory: URL, byteLimit: Int = 96 * 1024 * 1024, authorized: @escaping () -> Bool = { true }) {
    self.directory = directory
    self.byteLimit = byteLimit
    self.authorized = authorized
  }

  deinit { if let handle { sqlite3_close(handle) } }

  /// Reject links, unexpected ownership and files readable by other users.
  private func exists(_ url: URL, directory: Bool) throws -> Bool {
    var info = stat()
    guard lstat(url.path, &info) == 0 else {
      if errno == ENOENT { return false }
      throw Failure.unavailable
    }
    guard info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
      info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
      directory || info.st_nlink == 1 else { throw Failure.unavailable }
    return true
  }

  private func removeDatabase() throws {
    guard try exists(directory, directory: true) else { return }
    for suffix in ["", "-journal", "-wal", "-shm"] {
      let item = directory.appendingPathComponent(file.lastPathComponent + suffix)
      if try exists(item, directory: false), unlink(item.path) != 0 { throw Failure.unavailable }
    }
  }

  public func erase() throws {
    try queue.sync {
      revoked = true
      if let handle { sqlite3_close(handle); self.handle = nil }
      guard try exists(directory, directory: true) else { return }
      let gate = try lockDirectory()
      defer { Darwin.close(gate) }
      try removeDatabase()
    }
  }

  // Only opening and removal need to exclude another process. Never hold
  // this lock while reading workspace files or waiting on a disconnected disk.
  private func lockDirectory() throws -> Int32 {
    let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK)
    guard fd >= 0 else { throw Failure.unavailable }
    return fd
  }

  /// The OS may purge Caches during a long session. Do not keep writing
  /// through the unlinked SQLite descriptor or skip rebuilding warm rows.
  public func prepare() throws -> UUID {
    try queue.sync {
      guard authorized() else {
        revoked = true
        if let handle { sqlite3_close(handle); self.handle = nil }
        throw Failure.unavailable
      }
      if let handle {
        var info = stat()
        if let current = databaseIdentity, lstat(file.path, &info) == 0,
          current == (info.st_dev, info.st_ino), try exists(directory, directory: true),
          try exists(file, directory: false) { return generation }
        sqlite3_close(handle)
        self.handle = nil
      }
      do { _ = try open() }
      catch Failure.corrupt {
        try removeDatabase()
        throw Failure.corrupt
      }
      return generation
    }
  }

  private func failure(_ db: OpaquePointer) -> Failure {
    switch sqlite3_errcode(db) {
    case SQLITE_FULL: return .capacity
    case SQLITE_CORRUPT, SQLITE_NOTADB: return .corrupt
    default: return .unavailable
    }
  }

  private func open() throws -> OpaquePointer {
    if let handle { return handle }
    guard !revoked else { throw Failure.unavailable }
    if try !exists(directory, directory: true) {
      guard mkdir(directory.path, 0o700) == 0, try exists(directory, directory: true) else {
        throw Failure.unavailable
      }
    }
    let gate = try lockDirectory()
    defer { Darwin.close(gate) }
    guard authorized() else { throw Failure.unavailable }
    var folder = directory, attributes = URLResourceValues()
    attributes.isExcludedFromBackup = true
    try folder.setResourceValues(attributes)
    if try !exists(file, directory: false) {
      let fd = Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
      guard fd >= 0 else { throw Failure.unavailable }
      Darwin.close(fd)
    }
    var info = stat()
    guard try exists(file, directory: false), lstat(file.path, &info) == 0, let physical = realpath(file.path, nil)
    else { throw Failure.unavailable }
    defer { free(physical) }
    var connection: OpaquePointer?
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_PRIVATECACHE | SQLITE_OPEN_NOFOLLOW
    guard sqlite3_open_v2(physical, &connection, flags, nil) == SQLITE_OK, let db = connection else {
      if let connection { sqlite3_close(connection) }
      throw Failure.unavailable
    }
    handle = db
    databaseIdentity = (info.st_dev, info.st_ino)
    generation = UUID()
    sqlite3_busy_timeout(db, 40)
    sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(Self.maximumEntryBytes + 1024))
    // This database is never authoritative. Keep temp data and rollback
    // journals off disk and checksum each row against accidental damage.
    let sql = """
      PRAGMA trusted_schema=OFF;
      PRAGMA temp_store=MEMORY;
      PRAGMA journal_mode=MEMORY;
      PRAGMA synchronous=OFF;
      PRAGMA secure_delete=ON;
      PRAGMA page_size=4096;
      PRAGMA max_page_count=\(max(4, byteLimit / 4096));
      CREATE TABLE IF NOT EXISTS docs(
        scope BLOB NOT NULL, id BLOB NOT NULL, body BLOB NOT NULL, PRIMARY KEY(scope,id)
      ) WITHOUT ROWID;
      """
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
      let error = failure(db)
      sqlite3_close(db)
      handle = nil
      throw error
    }
    return db
  }

  private func query(_ sql: String, _ values: [Data], row: (Data) -> Void = { _ in }) throws {
    try queue.sync {
      do {
        let db = try open()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure(db) }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
          let status = value.withUnsafeBytes {
            sqlite3_bind_blob(statement, Int32(offset + 1), $0.baseAddress, Int32($0.count),
              unsafeBitCast(-1, to: sqlite3_destructor_type.self))
          }
          guard status == SQLITE_OK else { throw failure(db) }
        }
        while true {
          switch sqlite3_step(statement) {
          case SQLITE_DONE: return
          case SQLITE_ROW:
            guard let bytes = sqlite3_column_blob(statement, 0) else { throw Failure.corrupt }
            row(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0))))
          default: throw failure(db)
          }
        }
      } catch Failure.corrupt {
        if let handle { sqlite3_close(handle); self.handle = nil }
        try removeDatabase()
        throw Failure.corrupt
      }
    }
  }

  private func checksum(_ scope: Data, _ id: Data, _ body: Data) -> Data {
    var state = SHA256()
    state.update(data: scope)
    state.update(data: id)
    state.update(data: body)
    return Data(state.finalize())
  }

  public func load(scope: Data, id: Data) throws -> Data? {
    var result: Data?
    try query("SELECT body FROM docs WHERE scope=? AND id=?", [scope, id]) { bytes in
      guard bytes.count > 32 else { return }
      let body = Data(bytes.dropFirst(32))
      if bytes.prefix(32) == checksum(scope, id, body) { result = body }
    }
    return result
  }

  public func save(_ body: Data, scope: Data, id: Data) throws {
    guard body.count <= Self.maximumEntryBytes else { throw Failure.capacity }
    let value = checksum(scope, id, body) + body
    try query("INSERT OR REPLACE INTO docs(scope,id,body) VALUES(?,?,?)", [scope, id, value])
  }

  /// Called after a successful scan only. Deleted, unreadable and newly
  /// opened notes disappear from this cache even if no query matched them.
  public func prune(scope: Data, keeping: Set<Data>, cancelled: () -> Bool) throws {
    var stale: [Data] = []
    try query("SELECT id FROM docs WHERE scope=?", [scope]) {
      if !keeping.contains($0) { stale.append($0) }
    }
    for id in stale {
      if cancelled() { return }
      try query("DELETE FROM docs WHERE scope=? AND id=?", [scope, id])
    }
  }
}
