import Testing

@testable import OrbeMobile

extension SendingTests {
  @Test(
    "応答が届かなかった会話の開始は、Mac の宛先だけが替わった後には同じ ID で、登録し直した後には新しい ID で送り直す",
    arguments: [(.endpointChanged, 1), (.registered, 2)] as [(Registration.Outcome, Int)])
  func attemptAfterRegistering(outcome: Registration.Outcome, count: Int) async {
    macs.registrationOutcome = outcome
    await macs.finish(start(), with: .noResponse)
    let registration = Registration(macID: workspace.mac, macName: "MacBook Pro", code: "")
    #expect(await state.register(registration, deviceName: "iPhone") == nil)
    await macs.finish(start(), with: .noResponse)
    #expect(Set(macs.attempts).count == count)
  }
}
