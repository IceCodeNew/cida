import XCTest

@testable import Cida

@MainActor
final class SystemPermissionTests: XCTestCase {
  private var allowed: Set<String> = []
  private var trustedAll = false
  private var openedCount = 0

  func testPerAppAccessChecksTargetAppRejectsInvalidAndSupportsManageAction() throws {
    allowed = ["example.editor"]
    trustedAll = false
    openedCount = 0
    let permission = SystemPermission(
      isGranted: { [self] in trustedAll },
      request: { [self] in openedCount += 1 },
      checkApp: { [self] in allowed.contains($0) })

    XCTAssertTrue(permission.usesPerAppAccess)
    for invalid in [nil, "", " ", Bundle.main.bundleIdentifier] {
      XCTAssertFalse(permission.allowsAccess(to: invalid))
    }
    if #available(macOS 27.3, *) {
      XCTAssertFalse(permission.allowsAccess(to: try XCTUnwrap(SystemPermission.allApplicationsTarget)))
    }
    XCTAssertTrue(permission.allowsAccess(to: "example.editor"))
    XCTAssertFalse(permission.allowsAccess(to: "example.browser"))
    allowed.removeAll()
    XCTAssertFalse(permission.allowsAccess(to: "example.editor"))

    let model = AppModel(selectionAccess: permission, captureAccess: .fixed(granted: false))
    XCTAssertFalse(model.isSelectionAccessGranted)
    model.requestSelectionAccess()
    trustedAll = true
    model.refreshSelectionAccess()
    XCTAssertTrue(model.isSelectionAccessGranted)
    model.requestSelectionAccess()
    XCTAssertEqual(openedCount, 2)
  }
}
