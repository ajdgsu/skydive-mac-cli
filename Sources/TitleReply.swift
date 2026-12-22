import Foundation
import SQLite3

/// A marker ties the title to one request. It does not prove that the answer is true.
struct TitleReply: Equatable {
  enum Kind: String {
    case answer, blocked, clarification
  }

  let answer: String
  let kind: Kind
  var lines = false

  func rejection() -> TitleReplyFailure? {
    guard kind != .answer else { return nil }
    return TitleReplyFailure(Failure(answer, 4, kind.rawValue), kind: kind, message: answer)
  }

  func stopFailure(_ failure: Failure, format: AnswerFormat) -> TitleReplyFailure? {
    guard failure.kind == "stop_unconfirmed", failure.code == 2 else { return nil }
    if kind != .answer {
      return TitleReplyFailure(failure, kind: kind, message: answer)
    }
    // A malformed result must not replace the stop failure or be emitted as feedback.
    do {
      let rendered = try Answer(answer, format: lines ? .lines : format)
      guard !clean(rendered.text).isEmpty, rendered.text.utf8.count <= TitleRequest.maxBytes else {
        return nil
      }
      return TitleReplyFailure(failure, kind: kind, message: rendered.text)
    } catch {
      return nil
    }
  }
}

struct TitleReplyFailure: Error {
  let failure: Failure
  let feedback: [String: String]

  init(_ failure: Failure, kind: TitleReply.Kind, message: String) {
    self.failure = failure
    feedback = ["type": kind.rawValue, "message": message, "source": "verified-title"]
  }
}

struct TitleRequest {
  static let maxBytes = 65_536
  let marker = String(UUID().uuidString.prefix(8))
  let format: AnswerFormat
  init(format: AnswerFormat = .text) { self.format = format }

  func instructions(_ task: String) -> String {
    let multiline =
      format == .text
      ? " For line breaks replace <answer> with LINES followed by a JSON array of strings."
      : ""
    return task + format.instructions
      + " Set this task's title to OK <answer> \(marker), NO <reason> \(marker) if blocked, or ASK <question> \(marker) only if a user decision is needed. Replace the placeholder. For NO or ASK, state what you did and what remains. End without waiting. No secrets or on-screen or typed reply."
      + multiline
  }

  func parse(_ title: String) -> TitleReply? {
    let suffix = " " + marker
    let bareLines = format == .text && title.hasPrefix("LINES ")
    let nestedLines = format == .text && title.hasPrefix("OK LINES [")
    guard title.hasSuffix(suffix), bareLines || ["OK ", "NO ", "ASK "].contains(where: title.hasPrefix),
      title.utf8.count <= Self.maxBytes,
      title.rangeOfCharacter(from: .newlines) == nil, !title.contains("\t"), clean(title) == title
    else { return nil }
    let kind: TitleReply.Kind =
      title.hasPrefix("NO ") ? .blocked : title.hasPrefix("ASK ") ? .clarification : .answer
    let text = String(title.dropFirst(bareLines ? 6 : nestedLines ? 9 : kind == .clarification ? 4 : 3)
      .dropLast(suffix.count))
    guard !text.isEmpty, text == clean(text), !text.hasSuffix("…"), !text.hasSuffix("..."),
      !text.contains(marker), !text.contains("<answer>"), !text.contains("<reason>"),
      !text.contains("<question>")
    else { return nil }
    return TitleReply(answer: text, kind: kind, lines: bareLines || nestedLines)
  }
}

/// Skydive 26.1214 stores typed task metadata in schema 4. Read one new, exact
/// request. Never pick the latest title, inspect history, or write to the store.
final class TitleStore {
  private struct Identity: Equatable {
    let url: URL
    let device: dev_t
    let inode: ino_t
  }
  private let root: URL
  private let identity: Identity
  private let db: OpaquePointer
  private var firstID: Int64 = 0
  private var match: (id: Int64, submission: String)?
  private static let unavailable = Failure(
    "Cannot verify a single local Skydive task store (schema 4). Use --panel for a new request.",
    69, "title_store")
  private static let changed = Failure(
    "Cannot verify the task record. Inspect Skydive before retrying.", 2, "title_unconfirmed")

  static var location: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/com.openai.sky.dive/Tasks")
  }
  private static func identify(_ root: URL) throws -> Identity {
    func check(_ url: URL, _ kind: mode_t) throws -> stat {
      var info = stat()
      guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == kind,
        info.st_uid == getuid()
      else { throw unavailable }
      return info
    }
    _ = try check(root, S_IFDIR)
    let names = try? FileManager.default.contentsOfDirectory(atPath: root.path)
    let profiles = names?.filter { $0.utf8.count == 64 && $0.allSatisfy(\.isHexDigit) } ?? []
    guard profiles.count == 1 else { throw unavailable }
    let folder = root.appendingPathComponent(profiles[0])
    _ = try check(folder, S_IFDIR)
    let file = folder.appendingPathComponent("primary.sqlite3")
    let info = try check(file, S_IFREG)
    // Require the app's existing live WAL and shared memory. Don't create sidecars.
    for suffix in ["-wal", "-shm"] {
      _ = try check(folder.appendingPathComponent("primary.sqlite3" + suffix), S_IFREG)
    }
    return Identity(url: file, device: info.st_dev, inode: info.st_ino)
  }

  init(root: URL = TitleStore.location) throws {
    self.root = root
    identity = try Self.identify(root)
    var connection: OpaquePointer?
    let rc = sqlite3_open_v2(
      identity.url.path, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil)
    guard rc == SQLITE_OK, let connection else {
      sqlite3_close(connection)
      throw Self.unavailable
    }
    db = connection
    sqlite3_busy_timeout(db, 100)
    guard sqlite3_db_readonly(db, "main") == 1,
      sqlite3_exec(db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF;", nil, nil, nil)
        == SQLITE_OK,
      try scalar("PRAGMA user_version") == 4,
      try scalar("SELECT count(*) FROM sqlite_schema WHERE name='tasks' AND type='table'") == 1
    else { throw Self.unavailable }
    firstID = try scalar("SELECT coalesce(max(id),0) FROM tasks")
    // Check columns and JSON support even when there are no new rows.
    let stmt = try prepare(Self.query)
    sqlite3_finalize(stmt)
    try verify()
  }
  deinit { sqlite3_close(db) }

  private func prepare(_ sql: String) throws -> OpaquePointer {
    var s: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else {
      throw Self.unavailable
    }
    return s
  }
  private func scalar(_ sql: String) throws -> Int64 {
    let stmt = try prepare(sql)
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) == SQLITE_INTEGER
    else { throw Self.unavailable }
    return sqlite3_column_int64(stmt, 0)
  }
  func verify() throws {
    guard (try? Self.identify(root)) == identity, try scalar("PRAGMA user_version") == 4 else {
      throw Self.changed
    }
  }

  private static let query = """
    SELECT id, json_extract(CAST(record AS TEXT), '$.submission_id'),
           json_extract(CAST(record AS TEXT), '$.state'),
           json_extract(CAST(record AS TEXT), '$.title'),
           id = (SELECT max(id) FROM tasks)
    FROM tasks WHERE id > ?1
      AND json_extract(CAST(record AS TEXT), '$.source') = 'typed'
      AND json_extract(CAST(record AS TEXT), '$.request') = ?2 COLLATE BINARY
    LIMIT 2
    """

  private var latestState: String?
  private var isNewest = false
  var matchedCompletion: Bool { latestState == "done" }
  func ownsRunningTask(_ prompt: String) throws -> Bool {
    _ = try completedTitle(prompt: prompt)
    return isNewest && (latestState == "active" || latestState == "running")
  }

  // Clear evidence before any throwable read. Preserve the pinned identity,
  // but never use a previous poll to authorize cleanup after a failed read.
  func completedTitle(prompt: String) throws -> String? {
    latestState = nil
    isNewest = false
    try verify()
    let stmt = try prepare(Self.query)
    defer { sqlite3_finalize(stmt) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    guard sqlite3_bind_int64(stmt, 1, firstID) == SQLITE_OK,
      sqlite3_bind_text(stmt, 2, prompt, -1, transient) == SQLITE_OK
    else { throw Self.changed }
    let rc = sqlite3_step(stmt)
    if rc == SQLITE_DONE && match == nil { return nil }
    guard rc == SQLITE_ROW else { throw Self.changed }
    func text(_ n: Int32) -> String? {
      guard sqlite3_column_type(stmt, n) == SQLITE_TEXT,
        let bytes = sqlite3_column_text(stmt, n)
      else { return nil }
      let count = Int(sqlite3_column_bytes(stmt, n))
      guard count <= (n == 3 ? TitleRequest.maxBytes : 4096) else { return nil }
      return String(bytes: UnsafeBufferPointer(start: bytes, count: count), encoding: .utf8)
    }
    let id = sqlite3_column_int64(stmt, 0)
    guard let submission = text(1), !submission.isEmpty, let state = text(2) else {
      throw Self.changed
    }
    let oversized = sqlite3_column_bytes(stmt, 3) > TitleRequest.maxBytes
    let title = text(3)
    let newest = sqlite3_column_int(stmt, 4) == 1
    guard sqlite3_step(stmt) == SQLITE_DONE else { throw Self.changed }
    if let match, match.id != id || match.submission != submission { throw Self.changed }
    match = (id, submission)
    latestState = state
    isNewest = newest
    guard state == "done" else { return nil }
    if oversized {
      throw Failure(
        "Skydive completed the task, but the title exceeded 64 KiB. Check the result before retrying.",
        2, "reply_too_large")
    }
    return title ?? ""
  }
}
