import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - Accessibility
typealias AX = AXUIElement
func attr(_ e: AX, _ key: String) -> CFTypeRef? {
  var v: CFTypeRef?
  AXUIElementCopyAttributeValue(e, ("AX" + key) as CFString, &v)
  return v
}
func str(_ e: AX, _ k: String) -> String { attr(e, k) as? String ?? "" }
func on(_ e: AX, _ k: String) -> Bool { (attr(e, k) as? NSNumber)?.boolValue == true }
func children(_ e: AX) -> [AX] { attr(e, "Children") as? [AX] ?? [] }
func find(_ e: AX, depth: Int = 9, matching: (AX) -> Bool) -> AX? {
  if matching(e) { return e }
  if depth > 0 {
    for c in children(e) {
      if let found = find(c, depth: depth - 1, matching: matching) { return found }
    }
  }
  return nil
}

func value(_ e: AX) -> String? { attr(e, "Value") as? String }
final class Session {
  let sky: NSRunningApplication
  let root: AX
  var opened = false
  private var probedFocus = false
  private var composingSince: Double?
  var canCompose: Bool {
    guard let composingSince else { return false }
    return !interrupted && !sky.isTerminated && quiet(now() - composingSince + 0.8)
  }
  var requested = false, sent = false, confirmed = false
  var prompt = ""
  static let prefix = "Task: "
  init(_ app: NSRunningApplication) {
    sky = app
    root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 1.0)
  }
  // Only elapsed time and held controls, never an event tap or key contents.
  func quiet(_ seconds: Double) -> Bool { Self.quietDesktop(seconds) }
  static func quietDesktop(_ seconds: Double) -> Bool {
    quietDesktop(seconds, buttons: NSEvent.pressedMouseButtons,
                 flags: CGEventSource.flagsState(.hidSystemState)) {
      CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0)
    }
  }
  static func quietDesktop(_ seconds: Double, buttons: Int, flags: CGEventFlags,
                           elapsed: (CGEventType) -> Double) -> Bool {
    guard buttons == 0, flags.intersection([.maskShift, .maskControl, .maskAlternate,
                                           .maskCommand, .maskSecondaryFn]).isEmpty else { return false }
    let kinds: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                .leftMouseUp, .rightMouseUp, .otherMouseUp, .keyDown, .keyUp,
                                .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                .scrollWheel, .flagsChanged]
    return kinds.allSatisfy { elapsed($0) >= seconds }
  }
  func refreshLauncher() {
    // SwiftUI can render a placeholder before it exposes the text area.
    let started = now()
    guard launcher() != nil, idle(), item("Hide Composer") != nil, field() == nil,
      !interrupted, quiet(now() - started + 0.8), sky.hide() else { return }
    pauseFor(0.15)
    _ = sky.unhide()
    pauseFor(0.15)
    guard idle(), !interrupted, quiet(now() - started + 0.8) else { return }
    _ = sky.activate(options: [])
    waitFor(1.2) { self.field() != nil }
  }
  private var voiceStop = VoiceStop()

  private func switchToText(_ button: AX) {
    guard let accepted = voiceStop.dispatch({
      AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }) else { return }
    if !accepted {
      console.note("AI-DEGRADED: step=skydive-voice reason=dispatch-uncertain impact=observe-only recover=inspect-session")
    }
  }

  func settleAfterLaunch(acceptedAt: Double?) throws {
    // Cold launches can show the backdrop long before the editor is ready.
    let started = now()
    let refreshAt = started + 1.35
    var refreshed = false
    var stableSince: Double?
    let ready = waitFor(12, every: 0.12) {
      let owned = acceptedAt.map { self.quiet(now() - $0 + 0.1) } == true
      guard self.quiet(0.8) else { stableSince = nil; return false }
      if owned && now() > refreshAt && !refreshed && self.item("Hide Composer") != nil {
        refreshed = true
        self.refreshLauncher()
      }
      if let acceptedAt, let button = self.item("Stop Voice"), !interrupted,
        self.quiet(now() - acceptedAt + 0.1) {
        self.switchToText(button)
      }
      let filled =
        self.launcher() == nil
        ? self.item("Show Composer") != nil
        : (self.item("Hide Composer") != nil && self.field() != nil)
      if !filled || !self.idle() {
        stableSince = nil
        return false
      }
      if let start = stableSince { return now() - start > 0.75 }
      stableSince = now()
      return false
    }
    try checkInterrupt()
    if !ready && (!quiet(now() - started) || acceptedAt == nil || item("Stop Voice") != nil) {
      throw Failure("Desktop or session in use. Check Skydive before continuing.", 75, "user_active")
    }
    guard ready else {
      throw Failure(
        "Finish sign-in and Skydive onboarding in ChatGPT. Grant Skydive screen recording and accessibility, then repeat --setup.",
        69, "onboarding")
    }
    if let acceptedAt, quiet(now() - acceptedAt + 0.1), let editor = field(), value(editor) == "" {
      requested = true
    }
  }
  func item(_ name: String) -> AX? {
    guard let bar = attr(root, "MenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID(),
      let session = children(bar as! AX).first(where: { str($0, "Title") == "Session" }),
      let menu = children(session).first
    else { return nil }
    return children(menu).first { str($0, "Title") == name && on($0, "Enabled") }
  }
  @discardableResult func press(_ name: String) -> Bool {
    guard let e = item(name) else { return false }
    return AXUIElementPerformAction(e, kAXPressAction as CFString) == .success
  }
  func launcher() -> AX? {
    (attr(root, "Windows") as? [AX])?.first { str($0, "Title") == "Skydive Launcher" }
  }
  func field() -> AX? {
    guard let w = launcher() else { return nil }
    return find(w) { str($0, "Role") == "AXTextArea" && str($0, "Description") == "Instructions" }
  }
  func idle() -> Bool {
    guard !sky.isTerminated, let bar = attr(root, "MenuBar"),
      CFGetTypeID(bar) == AXUIElementGetTypeID(),
      let session = children(bar as! AX).first(where: { str($0, "Title") == "Session" }),
      let menu = children(session).first else { return false }
    var composers = 0
    for entry in children(menu) {
      guard str(entry, "Role") == "AXMenuItem" else { return false }
      let title = str(entry, "Title")
      if title.isEmpty {
        guard (attr(entry, "Enabled") as? NSNumber)?.boolValue == false else { return false }
        continue
      }
      guard let enabled = attr(entry, "Enabled") as? NSNumber else { return false }
      if !enabled.boolValue { continue }
      switch title {
      case "Stop Skydive", "Stop Voice", "Stop Skydive and Hide Composer": return false
      case "Show Composer", "Hide Composer": composers += 1
      default: break
      }
    }
    return composers == 1
  }
  func check() throws {
    opened = item("Show Composer") != nil
    guard idle(), item("Stop Skydive and Hide Composer") == nil else {
      throw Failure("Skydive is already in use. Finish the current session first.", 75)
    }
    guard opened || item("Hide Composer") != nil else {
      throw Failure("Cannot find the Skydive Session menu. Check the app version and language.", 69)
    }
    if opened && launcher() != nil {
      throw Failure("Skydive is transitioning. Try again when idle.", 75)
    }
    if !opened {
      guard let existing = field(), value(existing) == "" else {
        throw Failure("Skydive has a draft or is changing state. Left it untouched.", 75, "draft")
      }
    }
  }
  func openComposer() throws -> AX {
    try checkInterrupt()
    guard idle(), item("Stop Skydive and Hide Composer") == nil else {
      throw Failure("Skydive is already in use.", 75)
    }
    composingSince = now()
    guard canCompose else { throw Failure("Desktop in use; composer untouched.", 75, "user_active") }
    if opened {
      guard press("Show Composer") else { throw Failure("Could not open the composer.", 69) }
      requested = true
    }
    let ready = waitFor(6, every: 0.045) {
      guard self.canCompose else { return false }
      if self.requested, let button = self.item("Stop Voice"), self.canCompose {
        self.switchToText(button)
      }
      return self.field() != nil && self.idle() && self.canCompose
    }
    try checkInterrupt()
    guard ready, let f = field(), value(f) == "" else {
      throw Failure("No empty text composer. Check Skydive setup, permissions and drafts.", 75)
    }
    console.stage("Composer ready", live: "Preparing task")
    return f
  }
  // PID-targeted events only. No global typing and no system pasteboard.
  func key(_ code: CGKeyCode, _ text: String? = nil, beforePost: () throws -> Void = {}) throws {
    try checkInterrupt()
    guard !sky.isTerminated else { throw Failure("Skydive exited.", 69) }
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
    else { throw Failure("Unable to create keyboard events.", 77) }
    for event in [down, up] {
      event.flags = []
      if let text {
        let u = Array(text.utf16)
        event.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
      }
    }
    guard canCompose else { throw Failure("Desktop changed; input withheld.", 75, "user_active") }
    try beforePost()
    down.postToPid(sky.processIdentifier)
    up.postToPid(sky.processIdentifier)
  }
  // A running Skydive can keep its own key window while another app is frontmost.
  // AXFocused by itself is unreliable when the composer has just reopened.
  var warm: Bool {
    guard let w = launcher(), let key = attr(root, "FocusedWindow"), CFEqual(w, key),
      let editor = field(), value(editor) == ""
    else { return false }
    return true
  }
  static let coldComposer = Failure(
    "Skydive needs keyboard focus. Use --keep-open without --no-activate if a focus switch is acceptable.",
    69, "composer_focus")

  // hide() is asynchronous. Check actual focus and the typed prefix.
  func begin(_ f: AX, conservative: Bool = false, noActivate: Bool = false) throws -> Bool {
    guard value(f) == "" else { return false }
    if !on(f, "Focused") {
      guard !noActivate, canCompose else { return false }
      let hidden = sky.hide()
      pauseFor(conservative ? 0.42 : 0.045)
      waitFor(0.25) { !self.sky.isActive }
      if hidden && (conservative || !canCompose) {
        _ = sky.unhide()
        if conservative { pauseFor(0.30) }
      }
      guard canCompose else { return false }
      _ = sky.activate(options: [])
      guard waitFor(0.65, { self.sky.isActive }) else { return false }
      if conservative { pauseFor(0.38) }
    }
    if console.timing, let current = field() {
      console.note("composer active=\(sky.isActive) warm=\(warm) same=\(CFEqual(current, f)) focused=\(on(current, "Focused")) idle=\(idle()) quiet=\(quiet(0.8)) empty=\(value(current) == "")")
    }
    guard let target = field(), CFEqual(target, f), value(target) == "", idle(), quiet(0.8)
    else { return false }
    if !on(target, "Focused") {
      guard !noActivate, sky.isActive, attr(root, "FocusedUIElement") == nil,
        let windows = attr(root, "Windows") as? [AX],
        windows.filter({ str($0, "Title") == "Skydive Launcher" }).count == 1,
        !windows.contains(where: { on($0, "Modal") || (str($0, "Title") != "Skydive Launcher" &&
          find($0) { ["AXTextArea", "AXTextField"].contains(str($0, "Role")) } != nil) })
      else { return false }
      guard !probedFocus, quiet(0.8), sky.isActive, value(target) == "" else { return false }
      probedFocus = true
      console.note("AI-DEGRADED: step=skydive-focus reason=no-key-window impact=prefix-probe recover=inspect-composer")
    }
    if noActivate && (!warm || !on(target, "Focused")) { return false }
    try key(0, Self.prefix)
    return waitFor(0.5) { on(target, "Focused") && value(target) == Self.prefix }
  }
  func prepare(_ instructions: String, preferWarm: Bool = false, noActivate: Bool = false) throws {
    try checkTaskLength(instructions)
    if noActivate && (opened || !warm) { throw Self.coldComposer }
    let initial = try openComposer()
    if preferWarm && warm && !on(initial, "Focused") {
      _ = AXUIElementSetAttributeValue(initial, kAXFocusedAttribute as CFString, kCFBooleanTrue)
      waitFor(0.12) { on(initial, "Focused") }
    }
    if noActivate && (!warm || !on(initial, "Focused")) { throw Self.coldComposer }
    prompt = Self.prefix + instructions
    if try !begin(initial, noActivate: noActivate) {
      if noActivate { throw Self.coldComposer }
      try checkInterrupt()
      guard let fresh = field(), value(fresh) == "", idle(), quiet(1.5) else {
        throw Failure("Focus changed. No task submitted.", 75)
      }
      console.stage("Retrying on empty composer", live: "Restoring focus")
      guard try begin(fresh, conservative: true) else {
        throw Failure("No keyboard focus. Check Skydive and Accessibility.", 77)
      }
    }
    try checkInterrupt()
    guard let editor = field(), on(editor, "Focused"), value(editor) == Self.prefix, canCompose else {
      throw Failure("Unverified draft. Return withheld.")
    }
    console.stage("Focus verified", live: "Preparing task")
    let status = AXUIElementSetAttributeValue(
      editor, "AXSelectedText" as CFString, instructions as CFString)
    if status != .success && value(editor) == Self.prefix {
      var chunk = ""
      for scalar in instructions.unicodeScalars {
        if chunk.utf16.count + scalar.utf16.count > 24 {
          guard on(editor, "Focused") else { throw Failure("Focus lost. Return withheld.") }
          try key(0, chunk)
          chunk = ""
        }
        chunk.unicodeScalars.append(scalar)
      }
      if !chunk.isEmpty && on(editor, "Focused") { try key(0, chunk) }
    }
    guard waitFor(0.75, { value(editor) == self.prompt && on(editor, "Focused") }) else {
      throw Failure("The draft did not match the task. Return withheld.")
    }
  }
  static let pending = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".skydive-mac-cli-task.pending").path

  static func requireNoPendingTask() throws {
    if FileManager.default.fileExists(atPath: Self.pending) {
      console.stopState = "unconfirmed"
      throw Failure("Prior task unresolved. Verify Skydive and its effects before clearing the task marker.", 75, "pending_task")
    }
  }

  func stopButton() -> AX? {
    if let stop = item("Stop Skydive") { return stop }
    return item("Stop Skydive and Hide Composer")
  }

  func settleTask(store: TitleStore?, completed: Bool) throws {
    guard sent else { return }
    var stable: Double?
    let began = now()
    var attempted = false
    let settled = waitFor(4, every: 0.12, cleanup: true) {
      if self.idle() {
        if stable == nil { stable = now() }
        let finished = completed || attempted || store?.matchedCompletion == true
        return finished && now() - (stable ?? now()) >= 0.5
      }
      stable = nil
      if !completed, !attempted, self.confirmed, let store,
        let button = self.stopButton(), self.item("Stop Voice") == nil,
        let editor = self.field(), value(editor) == "", !self.sky.isTerminated {
        do {
          if try store.ownsRunningTask(self.prompt), let fresh = self.stopButton(),
            CFEqual(button, fresh), value(editor) == "", self.item("Stop Voice") == nil,
            self.quiet(now() - began + 0.5) {
            attempted = true
            if str(fresh, "Title") == "Stop Skydive and Hide Composer" {
              console.note("AI-DEGRADED: step=skydive-stop reason=combined-only impact=composer-hidden recover=check-session")
            }
            if AXUIElementPerformAction(fresh, kAXPressAction as CFString) != .success {
              console.note("Stop dispatch uncertain. Checking state only.")
            }
          }
        } catch {
          console.note("Cannot verify task ownership. Stop withheld.")
          return true
        }
      }
      return false
    }
    guard settled, stable != nil, idle(), unlink(Self.pending) == 0 else {
      console.stopState = "unconfirmed"
      console.note("Skydive stop unconfirmed. Inspect the session and effects; do not resend.")
      throw Failure("Task unresolved; inspect Skydive before continuing.", 2, "stop_unconfirmed")
    }
    console.stopState = attempted ? "stopped" : "idle"
  }

  static func reserveTaskMarker(at path: String) throws {
    let marker = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard marker >= 0 else { throw Failure("Cannot reserve task marker.", 75, "pending_task") }
    close(marker)
  }

  func submit() throws {
    try checkInterrupt()
    guard let draft = field(), on(draft, "Focused"), let actual = value(draft), actual == prompt,
      item("Stop Voice") == nil
    else {
      throw Failure("The draft or focus changed. Return withheld.")
    }
    // Keep the editor’s actual UTF-8 bytes for the binary SQLite match.
    prompt = actual
    // Build both events before reserving. After reservation the only remaining
    // operation is delivery, whose outcome must always be treated as uncertain.
    try key(36) {
      guard idle(), let latest = field(), CFEqual(latest, draft), on(latest, "Focused"),
        value(latest)?.utf8.elementsEqual(prompt.utf8) == true, canCompose else {
        throw Failure("Composer changed. Return withheld.", 75, "user_active")
      }
      try Self.reserveTaskMarker(at: Self.pending)
      console.stopState = "unconfirmed"
    }
    sent = true
    submitted = true
    console.stage("Sent", live: "Skydive is working")
    confirmed = waitFor(2, cleanup: true) {
      value(draft) == "" || self.field().map { value($0) == "" } == true
    }
    guard confirmed else {
      throw Failure("Submission unconfirmed. Inspect Skydive before retrying.", 2)
    }
    console.stage("Draft cleared", live: "Skydive is working")
  }

  func hideEmptyComposer(_ expected: AX) -> Bool {
    guard let composingSince, idle(), let hide = item("Hide Composer"),
      let current = field(), CFEqual(current, expected), value(current) == "",
      quiet(now() - composingSince + 0.8) else { return false }
    return AXUIElementPerformAction(hide, kAXPressAction as CFString) == .success
  }

  func finish(cancel: Bool) {
    guard !sky.isTerminated, requested || sent || !prompt.isEmpty,
      (!sent || console.stopState == "idle"), idle(), let f = field(),
      let composingSince, quiet(now() - composingSince + 0.8) else { return }
    if cancel && !prompt.isEmpty && value(f) == prompt && (!sent || confirmed) {
      if clearOwned(f, exact: prompt) { pauseFor(0.15) }
    }
    guard value(f) == "" else {
      console.note("Skydive has a draft. Left it open for review.")
      return
    }
    if requested {
      guard hideEmptyComposer(f) else {
        console.note("Composer state changed; left untouched.")
        return
      }
      if !waitFor(
        2.5, every: 0.06, cleanup: true,
        { self.item("Show Composer") != nil && self.launcher() == nil })
      {
        console.note("Skydive did not finish closing. Check its state.")
      }
    }
  }
}
func clearOwned(_ f: AX, exact: String) -> Bool {
  guard !exact.isEmpty, value(f) == exact else { return false }
  var range = CFRange(location: 0, length: exact.utf16.count)
  guard let selection = AXValueCreate(.cfRange, &range),
    AXUIElementSetAttributeValue(f, "AXSelectedTextRange" as CFString, selection) == .success,
    str(f, "SelectedText") == exact, value(f) == exact
  else { return false }
  return AXUIElementSetAttributeValue(f, "AXSelectedText" as CFString, "" as CFString) == .success
    && value(f) == ""
}
