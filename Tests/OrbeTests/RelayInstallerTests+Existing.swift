import CryptoKit
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension RelayInstallerTests {
  private nonisolated static let name = "orbe-relay-0123456789abcdef"

  private func makeStore(
    url: String = "https://\(name).example.workers.dev"
  ) throws -> RelayStoreFake {
    cloudflare.workers = [Self.name]
    return RelayStoreFake(
      RelayInstallation(
        url: try XCTUnwrap(URL(string: url)), token: Data(repeating: 7, count: 32),
        account: cloudflare.accounts[0], programHash: Data(repeating: 1, count: 32)))
  }

  func testReinstallingKeepsTheAddressAndTheToken() throws {
    let store = try makeStore()
    let old = try XCTUnwrap(store.relay)
    XCTAssertTrue(installer.hasNewProgram(for: old))
    XCTAssertEqual(
      try finish(.reinstall, for: store),
      .done(.placed(.init(kind: .updated, isSubdomainNew: false, route: nil))))
    let new = try XCTUnwrap(store.relay)
    XCTAssertEqual([new.url], [old.url])
    XCTAssertEqual(new.token, old.token)
    XCTAssertFalse(installer.hasNewProgram(for: new))
    let upload = try Upload(XCTUnwrap(cloudflare.sent(.put).first).body)
    XCTAssertEqual(upload.macTokenHash, Data(SHA256.hash(data: old.token)).base64URL)
    XCTAssertNil(upload.settings["migrations"])
  }

  func testReinstallingAfterTheSubdomainChangedMakesANewToken() throws {
    let store = try makeStore()
    let old = try XCTUnwrap(store.relay)
    cloudflare.subdomain = "renamed"
    XCTAssertEqual(
      try finish(.reinstall, for: store),
      .done(.placed(.init(kind: .moved, isSubdomainNew: false, route: nil))))
    let new = try XCTUnwrap(store.relay)
    XCTAssertEqual(new.url.absoluteString, "https://\(Self.name).renamed.workers.dev")
    XCTAssertNotEqual(new.token, old.token)
    let upload = try Upload(XCTUnwrap(cloudflare.sent(.put).first).body)
    XCTAssertEqual(upload.macTokenHash, Data(SHA256.hash(data: new.token)).base64URL)
  }

  func testReinstallingAMissingRelayPlacesANewOne() throws {
    let store = try makeStore()
    cloudflare.workers = []
    XCTAssertEqual(
      try finish(.reinstall, for: store),
      .done(.placed(.init(kind: .replacement, isSubdomainNew: false, route: nil))))
    let name = try XCTUnwrap(cloudflare.workers.first)
    XCTAssertNotEqual(name, Self.name)
    XCTAssertEqual(store.relay?.url.absoluteString, "https://\(name).example.workers.dev")
  }

  func testAFailedReinstallationKeepsTheRelay() throws {
    for call in [CloudflareFake.Call.inspect, .put, .expose] {
      let store = try makeStore()
      let old = store.relay
      cloudflare.faults[call] = [.refused(404, code: 10_001, message: "other")]
      XCTAssertEqual(
        try finish(.reinstall, for: store),
        .failed(
          .reinstall, .rejected(.init(status: 404, code: "10001", message: "other"))))
      XCTAssertEqual(store.relay, old)
      XCTAssertEqual(cloudflare.workers, [Self.name])
    }
    XCTAssertEqual(cloudflare.sent(.delete).count, 0)
  }

  func testAnotherAccountCannotChangeTheRelay() throws {
    for operation in [RelayInstaller.Operation.reinstall, .uninstall] {
      let store = try makeStore()
      cloudflare.accounts = [.init(id: "account-2", name: "Other")]
      XCTAssertEqual(
        try finish(operation, for: store),
        .failed(operation, .accountNotAuthorized(name: "Example")))
      XCTAssertNotNil(store.relay)
      XCTAssertEqual(cloudflare.workers, [Self.name])
      cloudflare.accounts = [.init(id: "account-1", name: "Example")]
    }
  }

  func testOtherAuthorizedAccountsAreNotTouched() throws {
    for operation in [RelayInstaller.Operation.reinstall, .uninstall] {
      let store = try makeStore()
      cloudflare.accounts = [
        .init(id: "account-2", name: "Other"), .init(id: "account-1", name: "Example"),
      ]
      XCTAssertTrue(try finish(operation, for: store).isDone)
      cloudflare.accounts = [.init(id: "account-1", name: "Example")]
    }
    XCTAssertFalse(cloudflare.requests.contains { $0.path.contains("account-2") })
  }

  func testUninstallingRemovesTheWorkerAndTheSavedRelay() throws {
    for isAlreadyGone in [false, true] {
      let store = try makeStore()
      if isAlreadyGone { cloudflare.workers = [] }
      XCTAssertEqual(try finish(.uninstall, for: store), .done(.uninstalled))
      XCTAssertEqual(cloudflare.workers, [])
      XCTAssertNil(store.relay)
    }
  }

  func testAFailedUninstallationKeepsTheSavedRelay() throws {
    let store = try makeStore()
    cloudflare.faults[.delete] = [.refused(500)]
    XCTAssertEqual(
      try finish(.uninstall, for: store), .failed(.uninstall, .rejected(.init(status: 500))))
    XCTAssertNotNil(store.relay)
    XCTAssertEqual(cloudflare.sent(.delete).count, 1)
  }

  func testAnAddressThatOrbeDidNotMakeIsNotTouched() throws {
    let addresses = [
      "https://\(Self.name).example.workers.dev.orbe.test", "https://blog.example.workers.dev",
      "http://\(Self.name).example.workers.dev", "https://\(Self.name).example.workers.dev:8443",
      "https://user@\(Self.name).example.workers.dev", "https://\(Self.name).example.workers.dev/a",
    ]
    for address in addresses {
      installer.start(.uninstall, for: try makeStore(url: address), language: .ja)
      XCTAssertEqual(installer.state, .failed(.uninstall, .unknownRelay), address)
    }
    XCTAssertEqual(TestIsolation.openedExternally, [])
  }

  func testAnAccountNameIsShownAsPlainText() throws {
    cloudflare.accounts = [.init(id: "account-1", name: #"Example\n\u202Etxt"#)]
    let store = RelayStoreFake()
    _ = try finish(.install, for: store)
    XCTAssertEqual(store.relay?.account.name, "Example txt")
  }
}
