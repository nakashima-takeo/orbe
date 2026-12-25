import OrbeJobCore
import OrbeSound
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ジョブの知らせを出し直す順番と、タブの知らせとの重なり。
extension JobConversationTabTests {
  /// いちばん長く待っている確認待ちを、見ている会話を除いて、音を鳴らさずに知らせ直す。ほかの知らせが出ている間は替えない。
  func testMissedWaitsAreShownAgainWithoutReplacingAPill() throws {
    _ = try start("!permission deploy", job: "first")
    let first = try XCTUnwrap(awaitJobPill().jobNotice)
    _ = try start("!permission deploy", job: "second")
    pumpMain(until: { shown != first }, timeout: 20, "次の確認待ちを知らせない")
    let second = try XCTUnwrap(shown)

    wc.remindOfJobs(isFrontmost: true)
    XCTAssertEqual(shown, second, "出ている間は替えない")

    wc.attentionStore.transientClicked()
    wc.remindOfJobs(isFrontmost: true)
    XCTAssertEqual(shown, first, "クリックしたピルは、もう出ていない")

    wc.openConversation(of: first)
    expirePill()
    wc.remindOfJobs(isFrontmost: false)
    XCTAssertEqual(shown, second, "会話のタブを見ている")
    XCTAssertEqual(try playedSounds(), [.waiting, .waiting])

    let failed = try fail("failing")
    wc.remindOfJobs(isFrontmost: true)
    XCTAssertEqual(shown?.event, .failed(run: failed), "確認待ちが、失敗の知らせを消した")
  }

  /// Orbe が前面に無い間の失敗は、ほかのアプリの後ろで Orbe をスクロールしても見ていたとみなさず、前面に戻ったときに 1 回だけ、
  /// 確認待ちより先に知らせ直す。
  func testMissedFailuresAreShownOnceWhenOrbeReturnsToTheFront() throws {
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    window.isKey = false
    _ = try fail("older")
    let latest = try fail("latest")
    operate()
    _ = try fail("clicked")
    wc.openConversation(of: try XCTUnwrap(shown))
    _ = try start("!permission deploy", job: "asking")
    pumpMain(until: { shown?.wait != nil }, timeout: 20, "確認待ちを知らせない")
    let sounds = try playedSounds()

    expirePill()
    wc.remindOfJobs(isFrontmost: false)
    XCTAssertNotNil(shown?.wait, "スリープから戻っただけでは、失敗を出さない")

    window.isKey = true
    expirePill()
    wc.remindOfJobs(isFrontmost: true)
    XCTAssertEqual(shown?.event, .failed(run: latest))
    XCTAssertEqual(others, "ほか 1 件")

    expirePill()
    wc.remindOfJobs(isFrontmost: true)
    XCTAssertNotNil(shown?.wait, "失敗を 2 回出し直した")
    XCTAssertEqual(try playedSounds(), sounds)
  }

  /// Orbe を前面にしたまま席を外した間の失敗は、ピルが消えた後の最初の操作で、1 回だけ、音を鳴らさずに知らせ直す。
  func testAFailureMissedAtTheFrontIsShownAtTheNextOperation() throws {
    let id = try fail("job")
    wc.attentionStore.transient = nil

    NSApp.sendEvent(.key("a", []))
    XCTAssertNil(shown, "ウィンドウの外の操作で知らせた")
    operate()

    XCTAssertEqual(shown?.event, .failed(run: id))
    XCTAssertNil(others)
    XCTAssertEqual(try playedSounds(), [.done])
    wc.attentionStore.transient = nil
    operate()
    XCTAssertNil(shown, "2 回出し直した")
  }

  /// 失敗のピルが出ている間に Orbe を操作していれば、見ていたとみなす。操作する前に次の知らせに替わった失敗は、見ていたとみなさない。
  func testAFailureShownWhileOperatingIsNotShownAgain() throws {
    let replaced = try fail("replaced")
    _ = try fail("seen")
    operate()
    wc.attentionStore.transient = nil

    operate()

    XCTAssertEqual(shown?.event, .failed(run: replaced))
    XCTAssertNil(others)
    wc.attentionStore.transient = nil
    wc.remindOfJobs(isFrontmost: true)
    XCTAssertNil(shown)
  }

  func testAFailureInFullScreenIsShownAfterLeavingIt() throws {
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    window.isFullScreen = true
    let id = try fail("job")

    operate()
    wc.attentionStore.transient = nil
    operate()
    wc.remindOfJobs(isFrontmost: true)
    XCTAssertNil(shown, "メニューバーが隠れている間に出し直した")

    window.isFullScreen = false
    operate()
    XCTAssertEqual(shown?.event, .failed(run: id))
  }

  /// 戻る前にやり直した実行の失敗は、もう知らせない。
  func testARerunFailureIsNotShownAgain() throws {
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    window.isKey = false
    let fixed = TestScratch.caseDir.appendingPathComponent("fixed")
    let id = try start(steps: [JobRunnerTests.shell("a", "test -e '\(fixed.path)'")])
    try awaitRun(id)
    XCTAssertEqual(shown?.event, .failed(run: id), "前提")
    try Data().write(to: fixed)
    _ = try runner.rerun(id)
    try awaitRun(id)
    XCTAssertEqual(try runner.store.run(id)?.status, .succeeded, "前提")

    wc.attentionStore.transient = nil
    window.isKey = true
    wc.remindOfJobs(isFrontmost: true)

    XCTAssertNil(shown)
  }

  func testARunThatFailsAgainAtOnceIsShownAgain() throws {
    let id = try start(
      ["params": ["blank": ["type": "string", "default": " "]]],
      steps: [JobRunnerTests.agent("a", "{{params.blank}}")])
    XCTAssertEqual(shown?.event, .failed(run: id), "前提")
    _ = try runner.rerun(id)
    XCTAssertNil(runner.runs[id], "前提: その場で失敗している")

    wc.attentionStore.transient = nil
    operate()

    XCTAssertEqual(shown?.event, .failed(run: id))
  }

  /// 見落としたきっかけの問題は、失敗より先に、1 回だけ知らせ直す。直った問題は出さない。
  func testMissedTriggerProblemsComeBeforeFailures() throws {
    try misfire("fixed")
    try misfire("older")
    try misfire("latest")
    let failed = try fail("failing")
    _ = try runner.emit("fixed", payload: .number(1), in: wc.current.id)

    wc.attentionStore.transient = nil
    operate()
    XCTAssertEqual(shown?.name, "latest")
    XCTAssertEqual(shown?.isTriggerProblem, true)
    XCTAssertEqual(others, "ほか 1 件")

    wc.attentionStore.transient = nil
    operate()
    XCTAssertEqual(shown?.event, .failed(run: failed))
    XCTAssertNil(others)

    wc.attentionStore.transient = nil
    operate()
    XCTAssertNil(shown)
  }

  /// きっかけの問題には、開く会話が無い。
  func testClickingATriggerProblemGoesToTheWorkspaceOfTheJob() throws {
    try misfire("job")
    let notice = try XCTUnwrap(shown)
    let workspace = wc.current.id
    wc.createWorkspace(name: "other", rootPath: TestScratch.caseDir.path)
    XCTAssertNotEqual(wc.current.id, workspace, "前提: 別の workspace にいる")

    wc.openConversation(of: notice)

    XCTAssertEqual(wc.current.id, workspace)
  }

  /// 会話のタブを開いていても、知らせるのはジョブだけ。タブの状態の変化としては知らせず、確認待ちも結果も 1 回ずつになる。
  func testAnOpenTabDoesNotRepeatTheNotices() throws {
    let id = try start("!permission first\n!permission second\n!stop refusal")
    let first = try XCTUnwrap(awaitJobPill().jobNotice)
    wc.openConversation(of: first)
    let body = try XCTUnwrap(wc.visibleTab?.harnessBody)
    _ = wc.openTab(workspaceIndex: wc.activeWorkspace, cwd: TestScratch.caseDir.path)
    wc.attentionStore.transient = nil

    try allow(in: body)
    XCTAssertNotEqual(try awaitJobPill().jobNotice, first)
    XCTAssertEqual(wc.attentionStore.rows, [])
    try allow(in: body)
    _ = try tabHub(of: body)

    XCTAssertEqual(shown?.event, .failed(run: id))
    XCTAssertEqual(try playedSounds(), [.waiting, .waiting, .done])
  }

  private var shown: JobNotice? { wc.attentionStore.transient?.jobNotice }

  private var others: String? {
    guard case .job(_, _, let others) = wc.attentionStore.transient?.content else { return nil }
    return others
  }

  /// Orbe のウィンドウでマウスの中ボタンを押す。ウィンドウを画面に出していないので、中のビューには届かない。
  private func operate() { NSApp.sendEvent(.mouse(.otherMouseDown, at: .zero, in: wc.window)) }

  private func expirePill() { wc.attentionStore.transient?.expiresAt = Date() }

  /// ジョブを失敗させ、その知らせが出るまで待つ。
  private func fail(_ job: String) throws -> UUID {
    let id = try start(steps: [JobRunnerTests.shell("a", "false")], job: job)
    try awaitRun(id)
    XCTAssertEqual(shown?.event, .failed(run: id), "前提: 失敗を知らせる")
    return id
  }

  /// ジョブと同じ名前のイベントで `when` の計算を誤りにし、その知らせが出るまで待つ。
  private func misfire(_ job: String) throws {
    let trigger = JobRunnerTests.event(["event": job, "when": "trigger.payload > 0"])
    _ = try runner.setJob(
      JobStoreTests.define(
        job, ["triggers": [trigger]], steps: [JobRunnerTests.shell("a", "true")]),
      in: wc.current.id, basedOn: nil)
    _ = try runner.emit(job, payload: .string("x"), in: wc.current.id)
    XCTAssertEqual(shown?.name, job, "前提: 問題を知らせる")
  }

  private func playedSounds() throws -> [AgentSoundEvent] {
    try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake).played.map(\.event)
  }
}
