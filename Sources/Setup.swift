import AppKit
import ApplicationServices
import Security

/// Launch via ChatGPT so a new Skydive process inherits its normal account session.
enum Setup {
  static let skyID = "com.openai.sky.dive"
  static let chatID = "com.openai.codex"
  static let guide = "https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac"

  static func apps(_ id: String) -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
  }
  static func requirement(_ id: String) throws -> SecRequirement {
    var req: SecRequirement?
    let spec =
      "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"2DC432GLL2\""
    guard SecRequirementCreateWithString(spec as CFString, [], &req) == errSecSuccess, let req
    else {
      throw Failure("Cannot validate the OpenAI app signature.", 69, "identity")
    }
    return req
  }
  static func verify(_ app: NSRunningApplication, _ id: String) throws {
    var code: SecCode?
    let attributes = [kSecGuestAttributePid as String: app.processIdentifier] as CFDictionary
    let req = try requirement(id)
    guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
      SecCodeCheckValidity(code, [], req) == errSecSuccess
    else {
      throw Failure(
        "Could not verify the running OpenAI app. Open the official Mac app and retry --check.", 69,
        "identity")
    }
  }

  static func permissions(prompt: Bool) throws {
    let desktop = CGSessionCopyCurrentDictionary() as? [String: Any]
    guard let desktop, desktop["CGSSessionScreenIsLocked"] as? Bool != true,
      desktop["kCGSSessionOnConsoleKey"] as? Bool != false
    else {
      throw Failure("Use a local, unlocked macOS desktop session.", 69, "desktop")
    }
    if prompt && !AXIsProcessTrusted() {
      let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
      _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
    if prompt && AXIsProcessTrusted() && !CGPreflightPostEventAccess() {
      _ = CGRequestPostEventAccess()
    }
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
      throw Failure(
        "Run --setup in the same host. In System Settings → Privacy & Security → Accessibility, allow the calling app or terminal, reopen it if needed, then run --check.",
        77, "accessibility")
    }
  }

  static func host() throws -> NSRunningApplication {
    if let running = apps(chatID).first {
      try verify(running, chatID)
      return running
    }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chatID) else {
      throw Failure(
        "Install the current ChatGPT Mac app, sign in, then select Skydive in its sidebar.", 69,
        "chatgpt_missing")
    }
    var code: SecStaticCode?
    let req = try requirement(chatID)
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
      SecStaticCodeCheckValidity(code, [], req) == errSecSuccess
    else {
      throw Failure(
        "Open the official ChatGPT Mac app manually. Unable to verify its signature.", 69,
        "identity")
    }
    var finished = false
    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) {
      _, _ in finished = true
    }
    waitFor(14, every: 0.12) { finished }
    guard let app = apps(chatID).first else {
      throw Failure(
        "Open ChatGPT on this Mac and sign in before running --setup.", 69, "chatgpt_launch")
    }
    try verify(app, chatID)
    return app
  }

  /// Traverse only container roles and exact button labels. Never type into ChatGPT.
  static func launchButton(_ root: AX) -> AX? {
    guard let windows = attr(root, "Windows") as? [AX] else { return nil }
    guard let focused = attr(root, "FocusedWindow"),
      let window = windows.first(where: { CFEqual($0, focused) }) else { return nil }
    var queue = [window]
    var found: AX?
    var index = 0
    let deadline = now() + 1.5
    while index < min(queue.count, 1600), now() < deadline {
      let e = queue[index]
      index += 1
      let role = str(e, "Role")
      if role == "AXButton", on(e, "Enabled"),
        str(e, "Title") == "Open Skydive" || str(e, "Description") == "Open Skydive"
      {
        if found != nil { return nil }
        found = e
      }
      if [
        "AXGroup", "AXWindow", "AXWebArea", "AXScrollArea", "AXSplitGroup", "AXToolbar",
        "AXSection",
      ].contains(role) {
        guard let kids = attr(e, "Children") as? [AX], queue.count + kids.count <= 1600 else { return nil }
        queue.append(contentsOf: kids)
      }
    }
    return index == queue.count ? found : nil
  }

  static var launchAttempts = 0
  static var acceptedAt: Double?
  static let marker = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".skydive-mac-cli-launch.pending").path

  static func launch(deadline: Double, existing: NSRunningApplication?, passive: Bool) throws -> (NSRunningApplication, Bool) {
    var state = LaunchState(pending: FileManager.default.fileExists(atPath: marker))
    var chat: NSRunningApplication?
    var activated = false
    var seen = existing
    var dispatchedAt: Double?
    var accepted = false
    while now() < deadline {
      try checkInterrupt()
      let instances = apps(skyID)
      switch state.next(instances: instances.count, quiet: Session.quietDesktop(1), remaining: deadline - now()) {
      case .wait:
        pauseFor(0.15)
      case .yield:
        throw Failure("Desktop busy or no unique Open Skydive control. Nothing sent.", 75, "launch_busy")
      case .inspect:
        guard instances.count == 1, let app = instances.first else {
          throw Failure("Multiple Skydive instances.", 75, "multiple_instances")
        }
        if let seen, seen != app { throw Failure("Skydive changed.", 75, "instance_changed") }
        seen = app
        if !app.isFinishedLaunching { pauseFor(0.15); continue }
        try verify(app, skyID)
        guard apps(skyID) == [app] else { throw Failure("Skydive changed.", 75, "instance_changed") }
        if state.pending && !passive && unlink(marker) != 0 { throw Failure("Check launch marker.", 75, "pending_launch") }
        acceptedAt = accepted ? dispatchedAt : nil
        return (app, state.attempts > 0 || existing == nil)
      case .locate:
        if passive || seen != nil { throw Failure("Skydive disappeared.", 75, "instance_changed") }
        if chat == nil { chat = try host() }
        guard let chat, apps(chatID) == [chat], apps(skyID).isEmpty,
          Session.quietDesktop(1), now() < deadline else { continue }
        if !chat.isActive && !activated {
          activated = true
          _ = chat.activate(options: [])
        }
        let root = AXUIElementCreateApplication(chat.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        var button: AX?
        waitFor(min(4, deadline - now()), every: 0.2) {
          if !apps(skyID).isEmpty || !Session.quietDesktop(0.8) { return true }
          if chat.isActive { button = launchButton(root) }
          return button != nil
        }
        guard let button, let window = attr(root, "FocusedWindow") else { continue }
        var names: CFArray?
        guard AXUIElementCopyActionNames(button, &names) == .success,
          (names as? [String])?.contains("AXPress") == true else {
          throw Failure("Pointer-only button. Open Skydive manually.", 69, "pointer_only")
        }
        let located = now()
        accepted = try state.dispatch(reserve: {
          let fd = open(marker, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
          guard fd >= 0 else { throw Failure("Check previous launch.", 75, "pending_launch") }
          close(fd)
        }, valid: {
          guard let fresh = launchButton(root), CFEqual(button, fresh),
            let current = attr(root, "FocusedWindow"), CFEqual(window, current),
            chat.isActive, apps(chatID) == [chat], apps(skyID).isEmpty,
            !interrupted, now() < deadline else { return false }
          return Session.quietDesktop(now() - located + 0.8)
        }, press: {
          dispatchedAt = now()
          launchAttempts += 1
          return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
        })
        if state.pending && state.attempts == 0 {
          guard unlink(marker) == 0 else { throw Failure("Check launch marker.", 75, "pending_launch") }
          state.cancelReservation()
        } else if state.pending && !accepted {
          console.note("Launch result uncertain; observing only.")
        }
      }
    }
    throw Failure("Launch not confirmed. Inspect before retrying.", 75, state.pending ? "pending_launch" : "launch_busy")
  }

  static func resolve(_ options: Options) throws -> (NSRunningApplication, Bool) {
    try permissions(prompt: options.setup || (!options.check && !options.noLaunch))
    let initial = apps(skyID)
    if initial.isEmpty && (options.check || options.noLaunch) {
      throw Failure("Skydive is closed. Inspect before setup.", 69, "skydive_closed")
    }
    return try launch(deadline: now() + 45, existing: initial.first, passive: options.check || options.noLaunch)
  }
}
