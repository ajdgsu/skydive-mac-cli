import Foundation

// Only an explicit preflight rejection may retry. AX errors can follow delivery.
// An AX error may arrive after delivery. Only observe the menu after dispatch.
struct VoiceStop {
  private(set) var attempted = false

  mutating func dispatch(_ press: () -> Bool) -> Bool? {
    guard !attempted else { return nil }
    attempted = true
    return press()
  }
}

struct LaunchState {
  enum Step { case wait, locate, inspect, yield }
  private(set) var rounds = 0
  private(set) var attempts = 0
  private(set) var pending: Bool
  init(pending: Bool) { self.pending = pending }

  mutating func next(instances: Int, quiet: Bool, remaining: Double) -> Step {
    if instances != 0 { return .inspect }
    if remaining <= 0 { return .yield }
    if pending || !quiet { return .wait }
    if rounds >= 3 { return .yield }
    rounds += 1
    return .locate
  }

  mutating func cancelReservation() {
    precondition(attempts == 0 && rounds > 0)
    pending = false
  }

  mutating func dispatch(reserve: () throws -> Void, valid: () -> Bool,
                         press: () -> Bool) rethrows -> Bool {
    guard !pending, rounds > 0, valid() else { return false }
    try reserve()
    pending = true
    guard valid() else { return false }
    attempts += 1
    return press()
  }
}
