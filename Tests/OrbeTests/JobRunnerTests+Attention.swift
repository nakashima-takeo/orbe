import OrbeJobCore
import OrbeSound
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  func testWithoutAWindowJobsAreNotifiedAndMissedOnesAreShownOnceTheScreenOpens() throws {
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    let sound = SoundPlayerFake()
    let session = startSession(soundPlayer: sound)
    harness = session.harnessRuntime
    Self.useFakeCLIs(in: harness)
    openRunner()
    session.connectJobs(runner)
    let attention = session.attention
    attention.connect(runner)
    var shown: JobNotice.Event? { attention.list.transient?.jobNotice?.event }

    try register("asking", steps: [Self.agent("a", "!permission deploy")])
    let asking = try start("asking")
    pumpMain(until: { attention.list.count == 1 }, timeout: 20, "確認待ちが一覧に載らない")
    let wait = JobNotice.Event.waitingInput(try XCTUnwrap(runner.conversationWaits.first))
    XCTAssertEqual(shown, wait)
    try register("passing", ["notify": "always"], steps: [Self.shell("a", "true")])
    let passing = try start("passing")
    _ = try ended(passing)
    XCTAssertEqual(shown, .succeeded(run: passing))
    try register("failing", steps: [Self.shell("a", "false")])
    let failing = try start("failing")
    _ = try ended(failing)
    XCTAssertEqual(shown, .failed(run: failing))
    try register(
      "watching", ["triggers": [Self.event(["when": "trigger.payload > 0"])]],
      steps: [Self.shell("a", "true")])
    _ = try emit(.string("x"))
    let problem = try XCTUnwrap(shown)
    XCTAssertEqual(attention.list.transient?.jobNotice?.isTriggerProblem, true)
    XCTAssertEqual(sound.played.map(\.event), [.waiting, .done, .done, .done])

    func expirePill() { attention.list.transient?.expiresAt = Date() }
    expirePill()
    attention.screenDidChange(ScreenVisibility(isKey: true, isFullScreen: true))
    attention.remindOfJobs(isFrontmost: true)
    XCTAssertEqual(shown, wait, "全画面の間は、続いている確認待ちだけを知らせ直す")
    expirePill()
    attention.userOperated()
    XCTAssertEqual(shown, wait)

    attention.screenDidChange(ScreenVisibility(isKey: true))
    for missed in [problem, .failed(run: failing)] {
      attention.userOperated()
      XCTAssertEqual(shown, missed)
      expirePill()
    }
    XCTAssertEqual(sound.played.count, 4, "知らせ直すときは鳴らさない")

    let conversation = try XCTUnwrap(runner.conversationWaits.first).conversation
    XCTAssertTrue(session.store.containsHarnessConversation(conversation), "前提: タブがある")
    try runner.cancel(asking)
    pumpMain(until: { attention.list.rows.isEmpty }, timeout: 20, "終わった確認待ちが一覧に残る")
    _ = try ended(asking)
    XCTAssertFalse(
      session.store.containsHarnessConversation(conversation), "中断した実行のタブが残る")
  }

  private func startSession(soundPlayer: SoundPlayerFake) -> SessionController {
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [
            WorkspaceState(
              name: "main", rootPath: "/tmp", activeTab: 0, tabs: [.terminal(cwd: "/tmp")],
              id: Self.workspace)
          ])))
    let session = SessionController(terminals: TabTerminalsFake(), soundPlayer: soundPlayer)
    session.start()
    return session
  }
}
