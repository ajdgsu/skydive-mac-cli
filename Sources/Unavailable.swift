import AppKit
import ApplicationServices

// No generic "Retry" handler. Only Skydive's own unavailable banner qualifies.
struct RetryEvidence {
  var unavailable = false
  var buttons = 0
  var enabled = false
  mutating func observe(role: String, labels: [String], actionable: Bool) {
    let words = labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    if role == "AXStaticText" && words.contains(where: {
      ["skydive is unavailable", "skydive is unavailable.", "skydive 暂不可用", "skydive 不可用"].contains($0)
    }) { unavailable = true }
    if role == "AXButton" && words.contains(where: { $0 == "retry" || $0 == "重试" }) {
      buttons += 1
      enabled = actionable
    }
  }
  var eligible: Bool { unavailable && buttons == 1 && enabled }
}

struct RetryBudget {
  private(set) var attempts = 0
  private var next: Double = 0
  private var since: Double?
  mutating func observe(_ visible: Bool, at time: Double) -> Bool {
    guard visible else { since = nil; return false }
    if since == nil { since = time }
    return attempts < 3 && time >= next && time - (since ?? time) >= 0.5
  }
  mutating func sent(at time: Double) {
    attempts += 1
    since = nil
    next = time + (attempts == 1 ? 5 : 15)
  }
}

extension Session {
  func unavailableButton() -> AX? {
    guard !sky.isTerminated, let windows = attr(root, "Windows") as? [AX] else { return nil }
    var candidate: AX?
    let until = now() + 0.45
    for window in windows {
      var nodes = [window], evidence = RetryEvidence(), button: AX?
      var index = 0
      while index < nodes.count {
        guard nodes.count <= 256, now() < until else { return nil }
        let node = nodes[index]
        index += 1
        let role = str(node, "Role")
        if role == "AXTextArea" || role == "AXTextField" || role == "AXWebArea" { continue }
        if role == "AXStaticText" || role == "AXButton" {
          let count = evidence.buttons
          evidence.observe(role: role, labels: [str(node,"Title"), str(node,"Description"), str(node,"Value")],
                           actionable: on(node, "Enabled"))
          if evidence.buttons != count { button = node }
        } else {
          nodes.append(contentsOf: children(node))
        }
      }
      if evidence.eligible, let button {
        guard candidate == nil else { return nil }
        candidate = button
      }
    }
    return candidate
  }
}

struct UnavailableRecovery {
  private var budget = RetryBudget()
  private var nextScan = 0.0
  private var previous: AX?
  mutating func inspect(_ session: Session, store: TitleStore, deadline: Double) throws {
    try inspect(clock: now, deadline: deadline, find: session.unavailableButton, authorized: {
      guard session.sent, session.confirmed, !session.sky.isTerminated,
        session.item("Stop Voice") == nil, let field = session.field(), value(field) == "",
        try store.ownsRunningTask(session.prompt), !interrupted, session.quiet(0.8),
        now() + 1 < deadline else { return false }
      return true
    }, press: { AXUIElementPerformAction($0, kAXPressAction as CFString) })
  }

  mutating func inspect(clock: () -> Double, deadline: Double, find: () -> AX?,
                        authorized: () throws -> Bool, press: (AX) -> AXError) rethrows {
    let time = clock()
    guard time >= nextScan, time + 2 < deadline, budget.attempts < 3 else { return }
    nextScan = time + 1
    let found = find()
    let stable = found.map { current in previous.map { CFEqual($0, current) } == true } == true
    previous = found
    guard budget.observe(found != nil, at: time), stable, let button = found,
      let fresh = find(), CFEqual(fresh, button), try authorized() else { return }
    previous = nil
    let status = press(fresh)
    budget.sent(at: clock())
    console.retryAttempts = budget.attempts
    if budget.attempts == 1 {
      console.note("AI-DEGRADED: step=skydive-session reason=unavailable impact=retry-delay recover=inspect-skydive")
    }
    console.note("AI-NOTE: skydive retry=\(budget.attempts) ax=\(status.rawValue)")
    if status != .success { nextScan = deadline }
  }
}
