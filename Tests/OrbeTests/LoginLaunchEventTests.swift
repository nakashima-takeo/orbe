import AppKit
import XCTest

@testable import Orbe

final class LoginLaunchEventTests: OrbeTestCase {
  func testOnlyAnOpenEventMarkedAsALoginItemIsALoginLaunch() {
    func event(_ id: Int, mark: Int?) -> NSAppleEventDescriptor {
      let event = NSAppleEventDescriptor(
        eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(id), targetDescriptor: nil,
        returnID: AEReturnID(kAutoGenerateReturnID),
        transactionID: AETransactionID(kAnyTransactionID))
      if let mark {
        event.setParam(
          NSAppleEventDescriptor(enumCode: OSType(mark)), forKeyword: AEKeyword(keyAEPropData))
      }
      return event
    }
    let login = Int(keyAELaunchedAsLogInItem)
    XCTAssertTrue(LoginLaunchEvent.isLoginLaunch(event(Int(kAEOpenApplication), mark: login)))
    XCTAssertFalse(LoginLaunchEvent.isLoginLaunch(event(Int(kAEOpenApplication), mark: nil)))
    XCTAssertFalse(
      LoginLaunchEvent.isLoginLaunch(
        event(Int(kAEOpenApplication), mark: Int(keyAELaunchedAsServiceItem))))
    XCTAssertFalse(LoginLaunchEvent.isLoginLaunch(event(Int(kAEReopenApplication), mark: login)))
    XCTAssertFalse(LoginLaunchEvent.isLoginLaunch(nil))
  }
}
