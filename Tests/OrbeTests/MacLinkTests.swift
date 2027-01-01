import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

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
    Task { _ = try? await link.start(request) }
    pumpMain(until: { link.state?.starts.map(\.state) == ["failed"] }, "行が届かない")
    XCTAssertEqual(link.state?.starts.map(\.id), [request.requestId])
    try mac.access.requestLog.dismiss(request.requestId)
    pumpMain(until: { link.state?.starts == [] }, "消えたことが届かない")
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
    phone.awaitWaits([])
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
    awaitStatus(.unreachable(.noResponse), of: link)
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
    let silent = try RemoteListener(
      address: RemoteMac.loopback, port: .random(in: 40_000...49_151), reusesAddress: false)
    let accepted = LockedBox<[Int32]>([])
    silent.start(on: DispatchQueue(label: "silent-mac")) { descriptor, _ in
      accepted.mutate { $0.append(descriptor) }
    }
    addTeardownBlock {
      silent.stop()
      silent.waitUntilClosed()
      for descriptor in accepted.get() { close(descriptor) }
    }
    var info = try mac.offer()
    info.port = silent.port
    let registering = phone.register(info)
    phone.awaitWaits([10])
    phone.clock.advance(by: 10)
    XCTAssertEqual(try registering.failure(), .noResponse)

    let link = phone.link(
      to: RegisteredMac(
        id: info.macId, name: "", host: info.host, port: info.port, macKey: info.macKey))
    link.resume()
    phone.awaitWaits([10, 15])
    phone.clock.advance(by: 10)
    phone.awaitWaits([1, 5])
    phone.clock.advance(by: 1)
    phone.awaitWaits([4, 10])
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

  func testADeviceRemovedOnTheMacStopsTryingUntilItReturnsToTheFront() throws {
    let (mac, phone) = makePair()
    _ = try mac.register(RemoteDevice(name: "iPad"))
    let link = try phone.connect(to: mac)
    mac.access.remove(phone.deviceKey.publicKey)
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 1)
    awaitStatus(.unreachable(.notRegistered), of: link)

    let reading = Attempt { () async throws(RequestFailure) in try await link.screenText(of: 1) }
    XCTAssertEqual(try reading.failure(), .unreachable(.notRegistered, wasSent: false))
    phone.tailnet.turn(isUp: false)
    phone.link(to: link.mac).resume()
    phone.awaitWaits([1, 15])

    phone.tailnet.turn(isUp: true)
    link.suspend()
    link.resume()
    XCTAssertEqual(link.status, .connecting)
    awaitStatus(.unreachable(.notRegistered), of: link)
  }

  func testAnOrbeWithoutTheNeededVerbsIsRegisteredAsOutdated() throws {
    let (mac, phone) = makePair()
    let old = try StandInMac(for: mac, .verbs { $0.filter { $0 != "start_conversation" } })
    addTeardownBlock { @MainActor in old.stop() }
    let link = try phone.register(old.offer()).value()
    XCTAssertEqual(link.status, .unreachable(.orbeOutdated))
    phone.awaitWaits([2])

    link.suspend()
    link.resume()
    awaitStatus(.unreachable(.orbeOutdated), of: link)
    phone.awaitWaits([2])
  }

  func testStartingFromASourceNeedsItsVerbsButConnectingDoesNot() throws {
    let verbs = ["list_start_sources", "cancel_start"]
    for (offered, canStart) in [([], false), ([verbs[0]], false), (verbs, true)] {
      let (mac, phone) = makePair()
      let other = try StandInMac(
        for: mac, .verbs { $0.filter { !verbs.contains($0) } + offered })
      addTeardownBlock { @MainActor in other.stop() }
      let link = try phone.register(other.offer()).value()
      XCTAssertEqual(link.status, .connected)
      XCTAssertEqual(link.canStartFromSources, canStart, "\(offered)")
    }
  }

  func testAMacWithAnotherKeyIsNeitherRegisteredNorAnswered() throws {
    let (mac, phone) = makePair()
    let known = try phone.connect(to: mac).mac
    let impostor = try StandInMac(for: mac, .signsWithAnotherKey)
    addTeardownBlock { @MainActor in impostor.stop() }
    phone.deviceKey = DeviceKey(publicKey: phone.deviceKey.publicKey) { data in
      XCTFail("Mac を確かめる前に署名した")
      return data
    }
    let link = phone.link(to: impostor.address(of: known))
    link.resume()
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 15)
    awaitStatus(.unreachable(.noResponse), of: link)

    XCTAssertEqual(try phone.register(impostor.offer()).failure(), .noResponse)
  }
}
