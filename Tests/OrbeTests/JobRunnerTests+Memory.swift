import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 終わったステップの会話が、メモリーに残らないこと。
///
/// 壊れると何が起きるか: 夜通し動くジョブの会話が、Orbe を終了するまで増え続ける。
extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport

  private final class Traces {
    weak var running: RunningConversation?
    weak var hub: HarnessHub?
  }

  /// 動いているステップと、その会話を、解放を妨げずに見張る。
  private func traces(
    _ name: String, file: StaticString = #filePath, line: UInt = #line
  ) -> Traces {
    let traces = Traces()
    pumpMain(
      until: {
        traces.running = runner.conversations.first
        for entry in harness.hubRegistry.entries.values {
          if case .starting(let hub) = entry { traces.hub = hub }
          if case .active(let hub) = entry { traces.hub = hub }
        }
        return traces.running != nil && traces.hub != nil
      }, timeout: 20, "前提: \(name) の会話が開く", file: file, line: line)
    return traces
  }

  private func assertReleased(
    _ traces: Traces, _ name: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: { traces.running == nil && traces.hub == nil }, timeout: 20,
      "\(name): ステップか会話が残っている", file: file, line: line)
  }

  /// どの終わり方でも解放される。会話を続けたとき、子エージェントを起動したとき、別の CLI へ引き継いだときも同じ。
  func testAConversationIsReleasedOnceItsStepEnds() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try prioritize(.claude, .codex)
    let takeover = "!prompt-error-on claude/fake-small -32003 {}\n!say 続き"
    let agent = #"!tool Agent {"prompt":"!say 子"}"#
    let limited: JobFields = ["timeoutSeconds": 60]
    let steps: [String: JobFields] = [
      "succeeded": Self.agent("a", "!say x", limited),
      "refused": Self.agent("a", "!stop refusal", limited),
      "crashed": Self.agent("a", "!crash 3 broken"),
      "child": Self.agent("a", agent),
      "handed-over": Self.agent("a", takeover),
    ]
    for (name, step) in steps {
      try register(name, steps: [step])
      let id = try start(name)
      let traces = traces(name)

      let fails = ["refused", "crashed"].contains(name)
      XCTAssertEqual(try ended(id).status, fails ? .failed : .succeeded, name)
      assertReleased(traces, name)
    }

    try register(
      "continued",
      steps: [
        Self.agent("a", "!say 1"),
        Self.agent("b", "!hang", ["continueFrom": "a", "dependsOn": ["a"]]),
      ])
    let id = try start("continued")
    pumpMain(until: { runner.runs[id]?.steps["b"]?.status == .running }, "前提: 会話を続ける")
    let traces = traces("続き")
    try runner.cancel(id)
    XCTAssertEqual(try ended(id).status, .cancelled)
    assertReleased(traces, "続き")
  }

  /// 開く途中と、確認待ちの間に中断したとき。開けなかったときも同じ。
  func testAConversationThatIsStoppedOrNeverOpensIsReleased() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try register("hang", steps: [Self.agent("a", "!hang", ["timeoutSeconds": 60])])
    try register("ask", steps: [Self.agent("a", "!permission deploy")])

    let opening = try start("hang")
    let openingTraces = traces("開く途中")
    try runner.cancel(opening)
    XCTAssertEqual(try ended(opening).status, .cancelled)
    assertReleased(openingTraces, "開く途中")

    let asking = try start("ask")
    let askingTraces = traces("確認待ち")
    awaitStatus(.waitingInput, asking)
    try runner.cancel(asking)
    XCTAssertEqual(try ended(asking).status, .cancelled)
    assertReleased(askingTraces, "確認待ち")

    var layer = harness.effectiveSettingsForWorkspace(Self.workspace).layer
    layer[SettingKeys.harnessAdapterCommand(for: .claude)] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude --exit-code 3"
    let broken = EffectiveSettings(layer)
    harness.effectiveSettingsForWorkspace = { _ in broken }
    try register("broken", steps: [Self.agent("a", "!say x", ["cli": "claude"])])
    let unopened = try start("broken")
    let unopenedTraces = traces("開けない")
    XCTAssertEqual(try ended(unopened).status, .failed)
    assertReleased(unopenedTraces, "開けない")
  }

  /// タブで開いた会話も、実行が終わる前にタブを閉じたときと、終わった後まで開いていたときの、どちらでも解放される。後者では、タブが
  /// つなぎ直した会話も、タブを閉じると解放される。
  func testAConversationOpenedInATabIsReleased() throws {
    try Support.stageBundledOrbeMcp()
    AppStatePersistence.save(AppStateFile(cachedShellPath: "/usr/bin:/bin"))
    let window = WindowController(window: OrbeWindowFake())
    Self.useFakeCLIs(in: window)
    harness = window.harnessRuntime
    let job = JobKey(workspace: window.current.id, id: "job")
    folders[job.workspace] = TestScratch.caseDir.path
    openRunner()
    window.connectJobs(runner)
    try register("job", steps: [Self.agent("a", "!permission deploy")], in: job.workspace)
    let closeTab = { window.closeTab(try XCTUnwrap(window.current.selectedTab), origin: .gesture) }

    for (name, closesFirst) in [("終わる前に閉じる", true), ("終わった後に閉じる", false)] {
      let id = try runner.start(job, params: [:])
      let traces = traces(name)
      awaitStatus(.waitingInput, id)
      XCTAssertNotNil(window.openFirst(of: try runner.conversationsToOpen(of: id)), name)
      if closesFirst { try closeTab() }
      let inquiry = try XCTUnwrap(traces.hub?.currentInquiry).id
      try traces.hub?.answer(inquiryId: inquiry, with: .permission(optionId: "allow"))
      XCTAssertEqual(try ended(id).status, .succeeded, name)
      assertReleased(traces, name)
    }

    let tabTraces = Traces()
    pumpMain(
      until: {
        tabTraces.hub = harness.hubRegistry.activeHubs.first
        return tabTraces.hub?.owner == .tab
      }, timeout: 20, "前提: タブが会話をつなぎ直す")
    try closeTab()
    assertReleased(tabTraces, "タブの会話")
  }
}
