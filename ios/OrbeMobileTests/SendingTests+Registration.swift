import Testing

@testable import OrbeMobile

extension SendingTests {
  @Test(
    "応答が届かなかった会話の開始と予約は、Mac の宛先だけが替わった後には同じ ID で、登録し直した後には新しい ID で送り直す",
    arguments: [(.endpointChanged, 1), (.registered, 2)] as [(Registration.Outcome, Int)],
    [Sending.queued, .opening])
  func attemptAfterRegistering(result: (Registration.Outcome, count: Int), kind: Sending) async {
    macs.registrationOutcome = result.0
    await macs.finish(send(kind), with: .unlisted)
    let registration = Registration(macID: workspace.mac, macName: "MacBook Pro", code: "")
    #expect(await state.register(registration, deviceName: "iPhone") == nil)
    await macs.finish(send(kind), with: .unlisted)
    #expect(Set(macs.attempts).count == result.count)
  }
}
