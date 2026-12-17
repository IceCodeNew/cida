import AppKit
import ApplicationServices
import CoreGraphics

/// A privacy permission a feature needs: whether Cida holds it, and the way
/// to ask for it (`Design/spec/settings.md` §五). The system does not notify a
/// process when it is granted or revoked, so callers re-read `isGranted`.
struct SystemPermission: Sendable {
  let isGranted: @MainActor @Sendable () -> Bool
  let request: @MainActor @Sendable () -> Void
  var checkApp: (@MainActor @Sendable (String) -> Bool)? = nil

  var usesPerAppAccess: Bool { checkApp != nil }

  @MainActor
  func allowsAccess(to bundleIdentifier: String?) -> Bool {
    guard let checkApp else { return isGranted() }
    guard let id = bundleIdentifier, !id.isEmpty, !id.contains(where: \.isWhitespace),
      id != Bundle.main.bundleIdentifier, id != Self.allApplicationsTarget
    else { return false }
    return checkApp(id)
  }

  // Resolved at runtime so pre-27.3 SDK builds still honor Apple's constant on 27.3.
  static let allApplicationsTarget: String? = {
    guard #available(macOS 27.3, *), let handle = dlopen(nil, RTLD_LAZY) else { return nil }
    defer { dlclose(handle) }
    return dlsym(handle, "kAXTrustedCheckTargetAllApplications")
      .map { $0.assumingMemoryBound(to: Unmanaged<CFString>.self).pointee.takeUnretainedValue() as String }
  }()

  private static func isTrusted(for target: String) -> Bool {
    AXIsProcessTrustedWithOptions(
      ["AXTrustedCheckOptionTargetBundleIdentifier": target, "AXTrustedCheckOptionPrompt": false] as CFDictionary)
  }

  private static let accessibilityPane = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

  static let accessibility: SystemPermission = {
    if #available(macOS 27.3, *) {
      return SystemPermission(
        isGranted: { allApplicationsTarget.map(isTrusted(for:)) ?? false },
        request: { NSWorkspace.shared.open(accessibilityPane) },
        checkApp: isTrusted(for:))
    }
    return SystemPermission(
      isGranted: { AXIsProcessTrusted() },
      request: {
        guard !AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else { return }
        NSWorkspace.shared.open(accessibilityPane)
      })
  }()

  /// Capturing the screen. The system shows its own prompt only the first
  /// time it is asked, so asking also opens Privacy & Security › Screen
  /// Recording, where the switch lives.
  static let screenRecording = SystemPermission(
    isGranted: { CGPreflightScreenCaptureAccess() },
    request: {
      guard !CGRequestScreenCaptureAccess() else { return }
      if let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
      {
        NSWorkspace.shared.open(url)
      }
    }
  )

  /// Design fixtures and UI automation pin the state so they do not depend
  /// on the host.
  static func fixed(granted: Bool) -> SystemPermission {
    SystemPermission(isGranted: { granted }, request: {})
  }

  /// Posted by the system when the list of applications allowed to use
  /// accessibility changes.
  static let accessibilityDidChangeNotification = Notification.Name("com.apple.accessibility.api")
}
