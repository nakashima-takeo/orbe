import CryptoKit
import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeRemoteClient

@MainActor
final class MacLinkTests: OrbeTestCase {
  func makePair() -> (RemoteMac, Phone) {
    let (mac, phone) = (RemoteMac(), Phone())
    addTeardownBlock { @MainActor in
      phone.hangUp()
      mac.stop()
    }
    return (mac, phone)
  }

  func makeStandIn() throws -> StandInMac {
    let mac = try StandInMac()
    addTeardownBlock { @MainActor in mac.stop() }
    return mac
  }

  func awaitStatus(
    _ status: MacLink.Status, of link: MacLink, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(until: { link.status == status }, "\(link.status)", file: file, line: line)
  }

  private func tab(
    _ id: Int, in workspace: UUID, order: Int, _ title: String = "zsh"
  ) -> RemoteState.Tab {
    RemoteState.Tab(
      tabId: id, workspaceId: workspace, order: order, title: title, kind: "terminal", agent: nil,
      agentState: nil, stateChangedAt: nil, message: nil, dormant: false, heldByJob: false,
      acceptsInstruction: false)
  }

  private func request(_ id: String, raised seconds: TimeInterval) -> RemoteRequest {
    RemoteRequest(
      requestId: id, tabId: 1, job: nil, agent: "claude", kind: nil, heading: nil,
      raisedAt: RemoteTimestamp(RemoteMac.date + seconds), answerable: false, reason: "mac_only")
  }

  func testTheLinkFollowsEveryChangeOfTheMacInItsOrder() throws {
    let (mac, phone) = makePair()
    let (first, second) = (UUID(), UUID())
    func workspace(_ id: UUID, _ name: String, _ order: Int) -> RemoteState.Workspace {
      RemoteState.Workspace(id: id, name: name, rootPath: "/tmp", order: order)
    }
    mac.target.remoteState = RemoteState(
      workspaces: [workspace(first, "a", 0), workspace(second, "b", 1)],
      tabs: [tab(3, in: first, order: 0), tab(1, in: second, order: 0)],
      requests: [request("z", raised: 0), request("a", raised: 1)])
    let link = try phone.connect(to: mac)
    XCTAssertEqual(link.state, mac.target.remoteState)

    let changes = [
      RemoteState(
        workspaces: [workspace(first, "a", 0), workspace(second, "b", 1)],
        tabs: [
          tab(5, in: first, order: 0), tab(3, in: first, order: 1, "vim"),
          tab(1, in: second, order: 0),
        ], requests: [request("m", raised: 0.5), request("a", raised: 1)]),
      RemoteState(
        workspaces: [workspace(second, "c", 0), workspace(first, "a", 1)],
        tabs: [
          tab(1, in: second, order: 0), tab(5, in: second, order: 1), tab(3, in: first, order: 0),
        ], requests: []),
      RemoteState(
        workspaces: [workspace(second, "c", 0)],
        tabs: (0..<1000).map {
          tab($0, in: second, order: $0, String(repeating: "長い名前", count: 100))
        }, requests: []),
      RemoteState(workspaces: [workspace(second, "c", 0)], tabs: [], requests: []),
    ]
    for state in changes {
      mac.publish(state)
      pumpMain(until: { link.state == state }, "届かない変化がある")
    }
  }

  func testSnapshotIDChangesOnlyWhenReceivingTheFullState() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let initial = try XCTUnwrap(link.snapshotID)
    let state = RemoteState(workspaces: [], tabs: [tab(1, in: UUID(), order: 0)], requests: [])
    mac.publish(state)
    pumpMain(until: { link.state == state })
    XCTAssertEqual(link.snapshotID, initial)

    mac.goAway()
    awaitStatus(.connecting, of: link)
    XCTAssertEqual(link.snapshotID, initial)
    mac.comeBack()
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 1)
    awaitStatus(.connected, of: link)
    XCTAssertEqual(link.state, state)
    XCTAssertNotEqual(try XCTUnwrap(link.snapshotID), initial)
  }

  func testTheLinkFollowsTheStarts() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    mac.target.startOutcome = { StartConversationReply(outcome: .failed) }
    let request = StartConversationRequest(
      workspaceId: FakeControlTarget.workspaceId, agent: "claude", prompt: "直して",
      requestId: UUID())
    let deadline = link.makeDeadline()
    Task { _ = try? await link.start(request, by: deadline) }
    pumpMain(until: { link.state?.starts.map(\.state) == ["failed"] }, "行が届かない")
    XCTAssertEqual(link.state?.starts.map(\.id), [request.requestId])
    try mac.access.requestLog.dismiss(request.requestId)
    pumpMain(until: { link.state?.starts == [] }, "消えたことが届かない")
  }

  func testNotificationsTheLinkDoesNotKnowAreSkipped() throws {
    let mac = try makeStandIn()
    let phone = Phone()
    addTeardownBlock { @MainActor in phone.hangUp() }
    let link = phone.link(to: try mac.registered(macKey: PeerPublicKey(mac.key.publicKey)))
    link.resume()
    awaitStatus(.connected, of: link)
    for method in ["connection_closing", "later"] {
      mac.notify(#"{"jsonrpc":"2.0","method":"\#(method)","params":{"reason":"later"}}"#)
    }
    let id = UUID()
    let row = #"{"id":"\#(id)","name":"","rootPath":"/","order":0}"#
    mac.notify(
      #"{"jsonrpc":"2.0","method":"state_changed","params":{"workspaces":{"changed":[\#(row)],"#
        + #""removed":[]},"tabs":{"changed":[],"removed":[]}}}"#)
    pumpMain(until: { link.state?.workspaces.first?.id == id }, "次の通知が届かない")
    XCTAssertEqual(mac.connectionCount, 1)
  }

  func testALostLinkKeepsWhatItShowedAndConnectsAgainInASecond() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let state = RemoteState(
      workspaces: [], tabs: [tab(1, in: UUID(), order: 0)], requests: [])
    mac.publish(state)
    pumpMain(until: { link.state == state })

    phone.date += 100
    mac.goAway()
    awaitStatus(.connecting, of: link)
    XCTAssertEqual(link.state, state)
    XCTAssertEqual(link.mac.lastConnectedAt, phone.date)

    mac.target.remoteState = RemoteState(workspaces: [], tabs: [], requests: [])
    mac.comeBack()
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 1)
    awaitStatus(.connected, of: link)
    XCTAssertEqual(link.state, mac.target.remoteState)
    XCTAssertEqual(link.clockOffset, Phone.clockOffset - 100, accuracy: 0.001)
    phone.awaitWaits([5])
  }

  func testTheLinkGivesUpAfterTheGracePeriodAndRetriesLessAndLessOften() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    mac.goAway()
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 14)
    phone.awaitWaits([1, 1])
    XCTAssertEqual(link.status, .connecting)
    phone.clock.advance(by: 1)
    awaitStatus(.unreachable(.macUnreachable), of: link)
    XCTAssertEqual(link.state, mac.target.remoteState)
    for wait in [2, 4, 8, 16, 30, 30] {
      phone.awaitWaits([wait])
      phone.clock.advance(by: TimeInterval(wait))
    }
    phone.awaitWaits([30])
    phone.tailnet.changePath()
    phone.awaitWaits([2])
    mac.comeBack()
    phone.tailnet.changePath()
    awaitStatus(.connected, of: link)
  }

  func testAMacThatDoesNotAnswerIsGivenTenSecondsForEachConnection() throws {
    let (mac, phone) = makePair()
    let silent = try RemoteListener.forTest()
    keepSilent(silent)
    var info = try mac.offer()
    info.endpoint = .tailscale(host: RemoteMac.loopback.text, port: silent.port)
    let registering = phone.register(info)
    phone.awaitWaits([10, 10])
    phone.clock.advance(by: 10)
    XCTAssertEqual(try registering.attempt.failure(), .unreachable(.noResponse))

    let linkSecret = try XCTUnwrap(RegistrationSecret(.remoteNonce(), for: .link))
    let link = phone.link(to: RegisteredMac(info, linkSecret: linkSecret))
    link.resume()
    phone.awaitWaits([10, 10, 15])
    phone.clock.advance(by: 10)
    phone.awaitWaits([1, 5])
    phone.clock.advance(by: 1)
    phone.awaitWaits([4, 10, 10])
    phone.clock.advance(by: 4)
    awaitStatus(.unreachable(.noResponse), of: link)
  }

  func testNothingIsSentWhileTheDeviceIsOffTheTailnet() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    link.suspend()
    pumpMain(until: { mac.connectionCount == 0 })
    phone.tailnet.turn(isUp: false)
    link.resume()
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 15)
    awaitStatus(.unreachable(.noTailnet), of: link)
    XCTAssertEqual(mac.connectionCount, 0)
    phone.tailnet.turn(isUp: true)
    phone.tailnet.changePath()
    awaitStatus(.connected, of: link)
  }

  func testTheTailnetIsFoundByTheAddressesOfThisDevice() {
    let loopback = RemoteMac.loopbackRange.prefix
    XCTAssertTrue(TailnetInterface(prefix: loopback, on: "lo").isUp())
    XCTAssertFalse(TailnetInterface(prefix: loopback, on: "utun").isUp())
    XCTAssertFalse(TailnetInterface(prefix: [0x20, 0x01, 0x0d, 0xb8], on: "lo").isUp())
  }

  func testADeviceRemovedOnTheMacCannotConnect() throws {
    let (mac, phone) = makePair()
    _ = try mac.register(RemoteDevice(name: "iPad"))
    let link = try phone.connect(to: mac)
    mac.access.remove(phone.publicKey)
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 15)
    awaitStatus(.unreachable(.macUnreachable), of: link)
    let reading = Attempt { () async throws(RequestFailure) in try await link.screenText(of: 1) }
    XCTAssertEqual(try reading.failure(), .unreachable(.macUnreachable, wasSent: false))
    XCTAssertEqual(mac.connectionCount, 0)
  }

  func testALinkReconnectsAtOnceWhenTheAppReturnsToTheFront() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    mac.goAway()
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 15)
    awaitStatus(.unreachable(.noResponse), of: link)
    phone.awaitWaits([2])
    mac.comeBack()
    link.resume()
    awaitStatus(.connected, of: link)
  }

  func testALinkDoesNotConnectWhileTheKeyIsLocked() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    phone.lock.lock()
    mac.server.disconnect(deviceKey: phone.publicKey)
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 15)
    awaitStatus(.unreachable(.noResponse), of: link)
    phone.awaitWaits([])
    XCTAssertEqual(mac.connectionCount, 0)
    phone.lock.unlock()
    awaitStatus(.connected, of: link)
  }

  func testLeavingTheFrontWhileTheKeyIsLockedDoesNotConnect() throws {
    let phone = makePair().1
    let mac = try makeStandIn()
    let link = phone.link(to: try mac.registered(macKey: PeerPublicKey(mac.key.publicKey)))
    link.resume()
    awaitStatus(.connected, of: link)
    let watchCount = phone.lock.watchCount
    phone.lock.lock()
    mac.hangUp()
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 1)
    pumpMain(until: { phone.lock.watchCount > watchCount }, "待っていない")
    link.suspend()
    phone.lock.unlock()
    link.resume()
    awaitStatus(.connected, of: link)
    XCTAssertEqual(mac.connectionCount, 2)
  }

  func testLeavingTheFrontBeforeTheKeyIsUnlockedCutsTheNewConnection() throws {
    let (mac, phone) = makePair()
    let registering = phone.register(try mac.offer())
    try phone.approve(registering, on: mac)
    phone.lock.lock()
    let link = try registering.attempt.value()
    pumpMain(until: { phone.lock.watchCount == 2 }, "待っていない")
    XCTAssertEqual(mac.connectionCount, 1)
    link.suspend()
    pumpMain(until: { mac.connectionCount == 0 }, "接続が残る")
  }

  func testAnOrbeWithoutTheNeededVerbsIsRegisteredAsOutdated() throws {
    let phone = makePair().1
    let old = try makeStandIn()
    old.verbs.removeAll { $0 == "watch_state" }
    let registering = phone.register(old.info())
    registering.registration.accept(try registering.awaitCode())
    let link = try registering.attempt.value()
    awaitStatus(.unreachable(.orbeOutdated), of: link)
    phone.awaitWaits([2])

    link.suspend()
    link.resume()
    awaitStatus(.unreachable(.orbeOutdated), of: link)
    phone.awaitWaits([2])
  }

  func testStartingFromASourceNeedsItsVerbsButConnectingDoesNot() throws {
    let phone = makePair().1
    let verbs = ["list_start_sources", "cancel_start"]
    for (offered, canStart) in [([], false), ([verbs[0]], false), (verbs, true)] {
      let mac = try makeStandIn()
      mac.verbs = mac.verbs.filter { !verbs.contains($0) } + offered
      let link = phone.link(to: try mac.registered(macKey: PeerPublicKey(mac.key.publicKey)))
      link.resume()
      awaitStatus(.connected, of: link)
      XCTAssertEqual(link.canStartFromSources, canStart, "\(offered)")
    }
  }

  func testAMacWithAnotherKeyIsNeitherRegisteredNorAnswered() throws {
    let phone = makePair().1
    let impostor = try makeStandIn()
    let known = PeerPublicKey(P256.KeyAgreement.PrivateKey().publicKey)
    let link = phone.link(to: try impostor.registered(macKey: known))
    link.resume()
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 15)
    awaitStatus(.unreachable(.macUnreachable), of: link)

    var info = impostor.info()
    info.macKey = known
    XCTAssertEqual(try phone.register(info).attempt.failure(), .expired)
    XCTAssertEqual(impostor.requests, [])
  }
}
