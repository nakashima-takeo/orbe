import Foundation
import OrbePaths
import OrbeTestSupport
import XCTest

@testable import Orbe

final class LoginItemTests: OrbeTestCase {
  @discardableResult
  private func launch(
    _ backend: FakeLoginItemBackend, channel: OrbePaths.Channel = .release
  ) -> LoginItem {
    let item = LoginItem(backend: backend, channel: channel, queue: backend.queue)
    item.prepareAtLaunch { _ in }
    backend.waitForResults()
    return item
  }

  private var isSettled: Bool {
    AppPreferences.current.bool(forKey: LoginItem.registrationSettledKey) == true
  }

  func testTheFirstReleaseLaunchRegistersOnceAndLaterLaunchesKeepItOff() {
    let backend = FakeLoginItemBackend(status: .off)
    launch(backend)
    XCTAssertEqual(
      backend.registerCount, 1,
      "testAnExistingDecisionIsOnlyRecorded・testTheDevChannelNeverRegistersAtLaunch・"
        + "testAChangeInSettingsStopsTheFirstRegistration の対の確認: "
        + "登録は、同じ時点で済む。遅れるなら、それらのテストの確認の時点も見直す")
    XCTAssertEqual(backend.mainThreadRequestCount, 0)
    XCTAssertTrue(isSettled)

    backend.status = .off
    launch(backend)
    XCTAssertEqual(backend.registerCount, 1)
    XCTAssertEqual(backend.status, .off)
  }

  func testAFailedFirstRegistrationIsRetriedAtTheNextLaunch() {
    let backend = FakeLoginItemBackend(status: .off)
    backend.statusAfterRegister = nil
    launch(backend)
    XCTAssertEqual(backend.registerCount, 1)
    XCTAssertFalse(isSettled)

    backend.statusAfterRegister = .on
    launch(backend)
    XCTAssertEqual(backend.registerCount, 2)
    XCTAssertTrue(isSettled)
  }

  func testAnExistingDecisionIsOnlyRecorded() {
    for status in [LoginItem.Status.on, .disabledInSystemSettings] {
      AppPreferences.current = InMemoryPreferences()
      let backend = FakeLoginItemBackend(status: status)
      launch(backend)
      XCTAssertEqual(backend.registerCount, 0, "\(status)")
      XCTAssertTrue(isSettled, "\(status)")
    }
  }

  func testTheDevChannelNeverRegistersAtLaunch() {
    let backend = FakeLoginItemBackend(status: .off)
    launch(backend, channel: .dev)
    XCTAssertEqual(backend.registerCount, 0)
    XCTAssertFalse(isSettled)
  }

  func testAChangeInSettingsStopsTheFirstRegistration() {
    for accepted in [true, false] {
      AppPreferences.current = InMemoryPreferences()
      let backend = FakeLoginItemBackend(status: .on)
      backend.statusAfterUnregister = accepted ? .off : nil
      let item = LoginItem(backend: backend, channel: .release, queue: backend.queue)
      item.refresh()
      backend.waitForResults()
      XCTAssertFalse(isSettled)
      item.toggle()
      backend.waitForResults()
      XCTAssertEqual(item.status, accepted ? .off : .on)

      backend.status = .off
      launch(backend)
      XCTAssertEqual(backend.registerCount, 0, "accepted: \(accepted)")
    }
  }

  func testReopeningAtLoginIsExcludedOnlyWhileOn() {
    let registered = FakeLoginItemBackend(status: .off)
    launch(registered)
    XCTAssertEqual(registered.excludeCount, 1)

    let off = FakeLoginItemBackend(status: .off)
    let item = launch(off, channel: .dev)
    XCTAssertEqual(off.excludeCount, 0)
    item.toggle()
    off.waitForResults()
    XCTAssertEqual(item.status, .on)
    XCTAssertEqual(off.excludeCount, 1)
    item.toggle()
    off.waitForResults()
    XCTAssertEqual(item.status, .off)
    XCTAssertEqual(off.excludeCount, 1)
    for (status, count) in [(LoginItem.Status.disabledInSystemSettings, 1), (.on, 2)] {
      off.status = status
      item.refresh()
      off.waitForResults()
      XCTAssertEqual(off.excludeCount, count, "\(status)")
    }
  }

  func testOnlyAnAppInAnApplicationsFolderIsEligible() {
    let folders = ["/Applications", "/Users/someone/Applications"].map {
      URL(fileURLWithPath: $0, isDirectory: true)
    }
    func isEligible(_ path: String?, isIsolated: Bool = false) -> Bool {
      LoginItemEligibility.isEligible(
        appURL: path.map { URL(fileURLWithPath: $0, isDirectory: true) }, isIsolated: isIsolated,
        applicationFolders: folders)
    }
    for path in [
      "/Applications/Orbe.app", "/Applications/Tools/Orbe.app",
      "/Users/someone/Applications/Orbe.app",
    ] {
      XCTAssertTrue(isEligible(path), path)
      XCTAssertFalse(isEligible(path, isIsolated: true), path)
    }
    for path in [
      "/Volumes/Orbe/Orbe.app", "/Users/someone/orbe/build/Orbe.app",
      "/ApplicationsOld/Orbe.app", "/Applications/Xcode.app/Contents/Developer/usr/bin",
    ] {
      XCTAssertFalse(isEligible(path), path)
    }
    XCTAssertFalse(isEligible(nil))
  }

  func testALinkInTheApplicationsFolderIsJudgedByItsDestination() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("Applications", isDirectory: true)
    let build = TestScratch.caseDir.appendingPathComponent("build/Orbe.app", isDirectory: true)
    for url in [folder, build] {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    let link = folder.appendingPathComponent("Orbe.app")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: build)
    XCTAssertFalse(
      LoginItemEligibility.isEligible(
        appURL: link, isIsolated: false, applicationFolders: [folder]))
  }
}
