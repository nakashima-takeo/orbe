import OrbeTerminalWire
import OrbeTestSupport
import XCTest

extension HostSwapTests {
  func testAnAdditionalScreenIsClosedForTheSwapInsteadOfRefusingIt() throws {
    _ = try startHost()
    let requester = try requester()
    let commit = try XCTUnwrap(requester.ghosttyCommit)
    try show(Self.other, launching: .echo).close()
    let viewer = try HostPeer.reaching(scratch("host.sock"))
    viewer.send(.view(Self.other, name: "別の画面"))
    pumpMain(until: { viewer.isAttached }, timeout: HostProcess.timeout, "追加の画面が付く")

    var refusal: String? = ""
    // 混んだ Mac では、読み取りの途中で期限が来ることがある。
    for attempt in 0..<Self.swapAttempts where refusal != nil {
      let version = try HostSwapFault("引き継ぎを読める", commit, "none", tried: [])
        .write(to: scratch("version-\(attempt)"))
      refusal = try requestSwap(to: version, from: requester)
    }

    XCTAssertNil(refusal)
    pumpMain(until: { viewer.isClosed }, timeout: HostProcess.timeout, "追加の画面の接続が閉じる")
  }
}
