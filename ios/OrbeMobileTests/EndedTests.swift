import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct EndedTests {
  let macs = SampleMacs(SampleData(now: Date(), including: .secondRequest))
  let state: AppState
  let migration = RequestContent.permission(SampleTexts.migration)

  init() { state = AppState(macs: macs) }

  func followed(_ shown: Detail, _ subject: Subject) -> Detail.Body {
    shown.followed(by: Detail(subject, in: state), for: subject, in: state).body
  }

  @Test("開いている問い合わせが Mac で回答されると、中身を残してボタンを消し、次の問い合わせには替わらない")
  func answeredOnMac() throws {
    let subject = Subject.tab(SampleData.emitTab)
    let shown = try state.detail(subject)
    #expect(followed(shown, subject) == shown.body)
    macs.endOnMac(SampleData.emitRequest)
    #expect(
      followed(shown, subject)
        == .request(SampleData.emitRequest, migration, ending: "この問い合わせは終了しています"))
    #expect(try state.request(of: subject).0 == SampleData.adapterRequest)
  }

  @Test("開いている問い合わせに Mac でだけ答えられるようになっても、その中身のまま案内を出し、次の問い合わせには替わらない")
  func movedToMac() throws {
    let subject = Subject.tab(SampleData.emitTab)
    let request = SampleData.emitRequest
    let shown = try state.detail(subject)
    func follow(_ detail: Detail) -> Detail {
      detail.followed(by: Detail(subject, in: state), for: subject, in: state)
    }
    macs.setAnswerable(false, request)
    #expect(try state.request(of: subject).0 == SampleData.adapterRequest)
    let moved = follow(shown)
    #expect(moved.body == .request(request, migration, ending: "MacBook Pro で回答してください"))
    macs.setAnswerable(true, request)
    #expect(follow(moved).body == shown.body)
    macs.endOnMac(request)
    #expect(follow(moved).body == .request(request, migration, ending: "この問い合わせは終了しています"))
  }

  @Test("行から開いた問い合わせが Mac で回答されると、見出しから待ちの印を消す") func endedRequestIsNotWaiting() throws {
    let subject = Subject.request(SampleData.emitRequest)
    let shown = try state.detail(subject)
    macs.endOnMac(SampleData.emitRequest)
    let ended = shown.followed(by: Detail(subject, in: state), for: subject, in: state)
    #expect(ended.header.title == "emit API の移行")
    #expect(ended.header.state == nil)
  }

  @Test("Mac で回答された後も、見出しには、その会話の今の状態を出す") func headerFollowsAfterEnding() async throws {
    let subject = Subject.tab(SampleData.emitTab)
    func follow(_ detail: Detail) -> Detail {
      detail.followed(by: Detail(subject, in: state), for: subject, in: state)
    }
    let shown = try state.detail(subject)
    macs.endOnMac(SampleData.emitRequest)
    let ended = follow(shown)
    #expect(ended.header.state == .waiting)
    _ = try await macs.answer(SampleData.adapterRequest, with: .choice("allow"))
    #expect(follow(ended).header.state == .working)
    #expect(follow(ended).body == ended.body)
  }

  @Test("中身を読み取る前に終了した問い合わせには、終了したことだけを出す") func endedBeforeReading() throws {
    let macs = SampleMacs(SampleData(now: Date()), isReadable: false)
    let state = AppState(macs: macs)
    let subject = Subject.request(SampleData.emitRequest)
    let shown = try state.detail(subject)
    macs.endOnMac(SampleData.emitRequest)
    #expect(
      shown.followed(by: Detail(subject, in: state), for: subject, in: state).body
        == .content(.message("この問い合わせは終了しています"), nil))
  }

  @Test(
    "送信に失敗した後に Mac で回答されると、届かなかった理由か、会話の確認を示し、送り直しは勧めない",
    arguments: [
      (.unreachable(.noAnswer), "この問い合わせは終了しています"), (.unavailable, "この問い合わせは終了しています"),
      (.undelivered(.macOnly), "この問い合わせは終了しています"),
      (.noResponse, "MacBook Pro に届いたかを確認できません。会話を確認してください。"),
      (.undelivered(.closed), "会話が閉じられたため、回答を送信できませんでした。"),
    ] as [(Failure, String)])
  func endedAfterFailure(failure: Failure, text: String) async throws {
    let macs = SampleMacs(SampleData(now: Date()), failingOnce: [.answer: failure])
    let state = AppState(macs: macs)
    let subject = Subject.tab(SampleData.emitTab)
    state.open(.detail(subject))
    let shown = try state.detail(subject)
    await state.choose(SampleTexts.permissionChoices[0], for: SampleData.emitRequest)
    macs.endOnMac(SampleData.emitRequest)
    #expect(
      shown.followed(by: Detail(subject, in: state), for: subject, in: state).body
        == .request(SampleData.emitRequest, migration, ending: text))
  }

  @Test("回答が届かないまま終わった質問では、見出しを押しても、届かなかった理由を残す") func movingAfterEnding() async throws {
    let macs = SampleMacs(
      SampleData(now: Date()), failingOnce: [.answer: .undelivered(.agentEnded)])
    let state = AppState(macs: macs)
    let subject = Subject.tab(SampleData.gatewayTab)
    state.open(.detail(subject))
    let shown = try state.detail(subject)
    guard case .request(let request, .questions(let questions), _) = shown.body else {
      throw NotRequest(body: shown.body)
    }
    func followed() -> Detail.Body {
      shown.followed(by: Detail(subject, in: state), for: subject, in: state).body
    }
    await state.choose(try #require(questions.choices.first), for: request)
    macs.endOnMac(request)
    let ended = Detail.Body.request(
      request, .questions(questions), ending: "エージェントが終了したため、回答を送信できませんでした。")
    #expect(followed() == ended)
    state.move(to: 1, in: questions.items, for: request)
    #expect(followed() == ended)
  }

  @Test("アプリから回答すると、次の問い合わせに替わる") func answeredHere() async throws {
    let subject = Subject.tab(SampleData.emitTab)
    state.open(.detail(subject))
    let shown = try state.detail(subject)
    await state.choose(SampleTexts.permissionChoices[0], for: SampleData.emitRequest)
    #expect(
      followed(shown, subject)
        == .request(SampleData.adapterRequest, .permission(SampleTexts.adapter)))
  }

  @Test("開いているタブが閉じると、中身を残し、入力欄をそのことの表示に替える") func closedTab() async throws {
    let subject = Subject.tab(SampleData.rateTab)
    let shown = try state.detail(subject)
    macs.closeTab(SampleData.rateTab)
    #expect(state.macs.all.hasClosed(SampleData.rateTab))
    guard case .content(let content, _) = shown.body else { throw NotRequest(body: shown.body) }
    #expect(followed(shown, subject) == .content(content, .status("このタブは閉じられています")))
  }
}
