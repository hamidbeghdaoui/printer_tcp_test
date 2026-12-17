import ApplicationServices
import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// Kept for the window's life: the channel answers only while it lives.
  private var barcodeKeyboard: BarcodeKeyboard?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    var windowFrame = self.frame
    self.contentViewController = flutterViewController
    // The navigation rail plus the printer page (400px side panel, 300px job
    // list, 380px receipt preview) need about 1220px; below that the printer
    // page overflows. Open at 1440x900 (or the screen size if smaller).
    let visible = (self.screen ?? NSScreen.main)?.visibleFrame.size
      ?? NSSize(width: 1440, height: 900)
    windowFrame.size = NSSize(
      width: min(1440, visible.width), height: min(900, visible.height))
    self.setFrame(windowFrame, display: true)
    self.contentMinSize = NSSize(width: 1220, height: 700)
    self.center()

    RegisterGeneratedPlugins(registry: flutterViewController)
    barcodeKeyboard = BarcodeKeyboard(
      messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}

/// The barcode scanner simulator's hands: types a code into another app the
/// way a USB scanner does — its keys one after another, then Return — so the
/// app under test hears a real scan and nothing in it has to change.
///
/// Posting keys to another app needs the Accessibility permission (System
/// Settings → Privacy & Security → Accessibility) and no App Sandbox.
final class BarcodeKeyboard {
  private let channel: FlutterMethodChannel
  private let queue = DispatchQueue(label: "sim.barcode.keys")

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "sim/barcode", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "isTrusted":
      let prompt = args["prompt"] as? Bool ?? false
      let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
      result(AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary))
    case "openSettings":
      let page = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
      if let url = URL(string: page) { NSWorkspace.shared.open(url) }
      result(nil)
    case "targets":
      result(targets())
    case "type":
      guard let bundleId = args["bundleId"] as? String,
        let text = args["text"] as? String
      else {
        result(FlutterError(code: "bad_args", message: "bundleId and text", details: nil))
        return
      }
      type(
        text, into: bundleId,
        gapMs: args["gapMs"] as? Int ?? 15,
        comeBack: args["comeBack"] as? Bool ?? true,
        result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// The apps a scan can go to: every running app with a window, this one
  /// left out.
  private func targets() -> [[String: Any]] {
    let me = Bundle.main.bundleIdentifier
    return NSWorkspace.shared.runningApplications.compactMap { app in
      guard app.activationPolicy == .regular,
        let id = app.bundleIdentifier, id != me
      else { return nil }
      return ["name": app.localizedName ?? id, "bundleId": id]
    }
  }

  private func type(
    _ text: String, into bundleId: String, gapMs: Int, comeBack: Bool,
    result: @escaping FlutterResult
  ) {
    guard AXIsProcessTrusted() else {
      result(FlutterError(code: "not_trusted", message: nil, details: nil))
      return
    }
    guard
      let app = NSRunningApplication.runningApplications(
        withBundleIdentifier: bundleId
      ).first
    else {
      result(FlutterError(code: "not_running", message: bundleId, details: nil))
      return
    }
    // The scan goes where the keyboard goes: bring the app to the front.
    if #available(macOS 14.0, *) {
      NSApp.yieldActivation(to: app)
      app.activate()
    } else {
      app.activate(options: [.activateIgnoringOtherApps])
    }
    let pid = app.processIdentifier
    queue.async {
      // Wait (up to a second) for it to take the keyboard.
      for _ in 0..<40 where !app.isActive { usleep(25_000) }
      usleep(120_000)
      let gap = useconds_t(max(1, gapMs) * 1000)
      for character in text {
        self.press(Self.keyCode(for: character), String(character), pid: pid)
        usleep(gap)
      }
      self.press(36, "\r", pid: pid)  // Return
      // Let the last keys land before the focus moves back.
      usleep(250_000)
      DispatchQueue.main.async {
        if comeBack { NSApp.activate(ignoringOtherApps: true) }
        result(true)
      }
    }
  }

  /// One key down and up, sent to that app alone: a focus change halfway
  /// cannot send the rest of the code somewhere else.
  private func press(_ keyCode: CGKeyCode, _ text: String, pid: pid_t) {
    let units = Array(text.utf16)
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down)
      else { continue }
      event.flags = []
      event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
      event.postToPid(pid)
    }
  }

  /// The US-layout key of a character, as a scanner's keyboard would press
  /// it; anything else rides on its letter alone.
  private static func keyCode(for character: Character) -> CGKeyCode {
    let codes: [Character: CGKeyCode] = [
      "0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25,
      "a": 0, "b": 11, "c": 8, "d": 2, "e": 14, "f": 3, "g": 5, "h": 4, "i": 34, "j": 38,
      "k": 40, "l": 37, "m": 46, "n": 45, "o": 31, "p": 35, "q": 12, "r": 15, "s": 1, "t": 17,
      "u": 32, "v": 9, "w": 13, "x": 7, "y": 16, "z": 6,
      "-": 27, "=": 24, ".": 47, "/": 44, " ": 49,
    ]
    return codes[Character(character.lowercased())] ?? 0
  }
}
