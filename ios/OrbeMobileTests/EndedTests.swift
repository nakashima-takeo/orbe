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
        == .unanswerable(SampleData.emitRequest, migration, "Mac で回答済みです"))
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
    #expect(moved.body == .unanswerable(request, migration, "MacBook Pro で回答してください"))
    macs.setAnswerable(true, request)
    #expect(follow(moved).body == shown.body)
    macs.endOnMac(request)
    #expect(follow(moved).body == .unanswerable(request, migration, "Mac で回答済みです"))
  }

  @Test("行から開いた問い合わせが Mac で回答されると、見出しから待ちの印を消す") func endedRequestIsNotWaiting() throws {
    let subject = Subject.request(SampleData.emitRequest)
    let shown = try state.detail(subject)
    macs.endOnMac(SampleData.emitRequest)
    let ended = shown.followed(by: Detail(subject, in: state), for: subject, in: state)
    #expect(ended.header.title == "emit API の移行")
    #expect(ended.header.state == nil)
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
