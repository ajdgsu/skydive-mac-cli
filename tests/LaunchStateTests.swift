@main struct LaunchStateTests {
  static func main() {
    for accepted in [false, true] {
      var stop = VoiceStop()
      precondition(stop.dispatch { accepted } == accepted)
      precondition(stop.dispatch { fatalError("duplicate Stop Voice") } == nil)
    }
    for pending in [false, true] {
      var warm = LaunchState(pending: pending)
      for count in [1, 2] {
        precondition(warm.next(instances: count, quiet: true, remaining: 10) == .inspect)
        precondition(warm.attempts == 0 && warm.rounds == 0)
      }
    }
    var state = LaunchState(pending: false)
    precondition(state.next(instances: 0, quiet: false, remaining: 10) == .wait)
    precondition(state.next(instances: 0, quiet: true, remaining: 9) == .locate)
    precondition(!state.dispatch(reserve: { fatalError() }, valid: { false }, press: { fatalError() }))
    precondition(state.next(instances: 0, quiet: true, remaining: 8) == .locate)
    var checks = 0
    precondition(!state.dispatch(reserve: {}, valid: { checks += 1; return checks == 1 }, press: { fatalError() }))
    state.cancelReservation()
    precondition(state.next(instances: 0, quiet: true, remaining: 7) == .locate)
    var clicks = 0
    precondition(!state.dispatch(reserve: {}, valid: { true }, press: { clicks += 1; return false }))
    precondition(!state.dispatch(reserve: { fatalError() }, valid: { true }, press: { fatalError() }))
    precondition(clicks == 1 && state.attempts == 1)
    var reconnect = LaunchState(pending: state.pending)
    precondition(reconnect.next(instances: 0, quiet: true, remaining: 3) == .wait)
    precondition(reconnect.next(instances: 1, quiet: true, remaining: 2) == .inspect)
    precondition(reconnect.next(instances: 0, quiet: false, remaining: 0) == .yield)
    var busy = LaunchState(pending: false)
    for _ in 1...3 { precondition(busy.next(instances: 0, quiet: true, remaining: 4) == .locate) }
    precondition(busy.next(instances: 0, quiet: true, remaining: 1) == .yield)
    print("Passed launch arbitration, takeover, pending reconnect and dispatch limits.")
  }
}
