import Foundation
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// キャッシュ `cwd` と DB 正本 `saved.cwd` が乖離した休眠ハーネスタブ宛の `open_file` / `open_diff`
/// （相対/絶対パスの正本連収束・兄弟連非汚染・既存連への合流切替・旧 worktree 拒否・失敗時無副作用・
/// DB 未発見時のキャッシュ `cwd` フォールバック）を守る。
extension WindowControllerHarnessControlTests {
  private struct DormantExpectation {
    let tab: WorkspaceTab
    let cwd: String
    let group: TabGroup
    let selected: WorkspaceTab
  }

  private func assertDormantUnchanged(
    _ expected: DormantExpectation,
    in wc: WindowController,
    scheduledSave: Bool,
    connectorCalled: Bool,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    guard case .dormant = expected.tab.harnessBody?.binding else {
      return XCTFail("失敗時は .dormant のまま", file: file, line: line)
    }
    XCTAssertFalse(expected.tab.activated, "失敗時は activated にならない", file: file, line: line)
    XCTAssertEqual(expected.tab.cwd, expected.cwd, "失敗時は cwd が変わらない", file: file, line: line)
    XCTAssertTrue(
      expected.tab.group === expected.group, "失敗時は所属連が変わらない", file: file, line: line)
    XCTAssertTrue(
      wc.activeTab === expected.selected, "失敗時は選択タブが変わらない", file: file, line: line)
    XCTAssertFalse(
      expected.group.view.isEditorOpen, "失敗時はエディターを開かない", file: file, line: line)
    XCTAssertFalse(scheduledSave, "失敗時は保存予約しない", file: file, line: line)
    XCTAssertFalse(connectorCalled, "失敗時は再開接続を起動しない", file: file, line: line)
  }

  /// 乖離した休眠ハーネス宛 `open_file` は相対パス・絶対パスとも旧兄弟連を汚染せず正本連で開き、
  /// 単独連から既存正本連へ合流したときも `activeDocument` を切り替える。
  func testOpenFileOnDormantHarnessWithDivergedCwdOpensInCanonicalGroup() throws {
    let repoA = try TempGitRepo()
    let repoB = try TempGitRepo()
    try repoA.write("in-a.txt", "from-a\n")
    try repoB.write("target.txt", "canonical\n")
    try repoB.write("other.txt", "existing\n")
    let (convRel, convAbs, convAdopt) = (UUID(), UUID(), UUID())
    seedConversation(id: convRel, cwd: repoB.root, title: "相対B")
    seedConversation(id: convAbs, cwd: repoB.root, title: "絶対B")
    seedConversation(id: convAdopt, cwd: repoB.root, title: "合流B")

    let wc = try restore(
      0,
      [
        WorkspaceState(
          name: "rel", rootPath: repoA.root, activeTab: 0,
          tabs: [.terminal(cwd: repoA.root), .harness(cwd: repoA.root, conversationId: convRel)]),
        WorkspaceState(
          name: "abs", rootPath: repoA.root, activeTab: 0,
          tabs: [.terminal(cwd: repoA.root), .harness(cwd: repoA.root, conversationId: convAbs)]),
        WorkspaceState(
          name: "adopt", rootPath: repoB.root, activeTab: 0,
          tabs: [.terminal(cwd: repoB.root), .harness(cwd: repoA.root, conversationId: convAdopt)]),
      ])
    defer { wc.finalizeHarnessForTermination() }

    // 1. 相対パス: 正本 repoB 基準で開き、兄弟 repoA 連は空のまま。
    let relTerm = wc.workspaces[0].tabs[0]
    let relHarness = wc.workspaces[0].tabs[1]
    guard case .success = wc.controlOpenFile(tabId: relHarness.id, path: "target.txt") else {
      return XCTFail("正本 cwd からの相対パス target.txt を開ける")
    }
    XCTAssertEqual(relHarness.group.key, repoB.root)
    XCTAssertEqual(
      relHarness.group.editor.activeDocument?.url,
      repoB.url("target.txt").resolvingSymlinksInPath())
    XCTAssertTrue(relTerm.group.editor.documents.isEmpty, "旧兄弟連を汚染しない")

    // 2. 絶対パス: 旧 repoA 配下の絶対パスでも正本 repoB 連へ収束して開き、旧兄弟連を汚染しない。
    let absTerm = wc.workspaces[1].tabs[0]
    let absHarness = wc.workspaces[1].tabs[1]
    guard case .success = wc.controlOpenFile(tabId: absHarness.id, path: repoA.url("in-a.txt").path)
    else {
      return XCTFail("絶対パス open_file が成功する")
    }
    XCTAssertEqual(absHarness.group.key, repoB.root)
    XCTAssertEqual(
      absHarness.group.editor.activeDocument?.url, repoA.url("in-a.txt").resolvingSymlinksInPath())
    XCTAssertTrue(absTerm.group.editor.documents.isEmpty, "絶対パスでも旧兄弟連を汚染しない")

    // 3. 単独連 → 既存 repoB 連への合流でも activeDocument が切り替わる。
    let adoptTerm = wc.workspaces[2].tabs[0]
    let adoptHarness = wc.workspaces[2].tabs[1]
    _ = try adoptTerm.group.editor.open(repoB.url("other.txt"), as: .pinned)
    guard
      case .success = wc.controlOpenFile(tabId: adoptHarness.id, path: repoB.url("target.txt").path)
    else {
      return XCTFail("既存正本連への合流 open_file が成功する")
    }
    XCTAssertTrue(adoptHarness.group === adoptTerm.group)
    XCTAssertEqual(
      adoptTerm.group.editor.activeDocument?.url, repoB.url("target.txt").resolvingSymlinksInPath())
  }

  /// 乖離した休眠ハーネス宛 `open_diff` は旧 worktree を無副作用で `-32000` 拒否し、正本 worktree を受理する。
  func testOpenDiffOnDormantHarnessWithDivergedCwdAcceptsCanonicalAndRejectsStaleWorktree() throws {
    let repoA = try TempGitRepo()
    let repoB = try TempGitRepo()
    try repoA.write("a.txt", "modified-in-a\n")
    try repoB.write("a.txt", "modified-in-b\n")
    let convId = UUID()
    seedConversation(id: convId, cwd: repoB.root, title: "正本B")

    let connectorCalled = LockedBox(false)
    let wc = try restore(
      0,
      [
        WorkspaceState(
          name: "main", rootPath: repoA.root, activeTab: 0,
          tabs: [.terminal(cwd: repoA.root), .harness(cwd: repoA.root, conversationId: convId)])
      ],
      resumeConnector: { saved, _, _, registry in
        connectorCalled.set(true)
        return try await registry.openResumed(
          conversationId: saved.id, options: Support.makeResumeOptions())
      })
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    var scheduledSave = false
    wc.saveDelay.schedule = { _, _ in scheduledSave = true }
    let termTab = wc.current.tabs[0]
    let harnessTab = wc.current.tabs[1]

    assertControlError(
      wc.controlOpenDiff(tabId: harnessTab.id, path: repoA.url("a.txt").path, kind: .workingTree),
      code: -32000, message: "not in the tab's worktree: \(repoA.url("a.txt").path)")
    assertDormantUnchanged(
      DormantExpectation(tab: harnessTab, cwd: repoA.root, group: termTab.group, selected: termTab),
      in: wc, scheduledSave: scheduledSave, connectorCalled: connectorCalled.get())

    let result = wc.controlOpenDiff(
      tabId: harnessTab.id, path: repoB.url("a.txt").path, kind: .workingTree)
    guard case .success = result else {
      return XCTFail("正本 worktree の diff を受理する: \(result)")
    }
    XCTAssertEqual(harnessTab.group.key, repoB.root)
    XCTAssertEqual(
      harnessTab.group.view.editor.diff?.id,
      EditorDiff.Key(root: repoB.root, path: "a.txt", kind: .workingTree))
    XCTAssertNil(termTab.group.view.editor.diff, "旧兄弟連へ diff を開かない")
  }

  /// 乖離した休眠ハーネス宛 `open_file` の失敗（不在・非 UTF-8）は無副作用で、
  /// DB 未発見の休眠ハーネスはキャッシュ `cwd` へフォールバックする。
  func testOpenFileFailureOnDormantHarnessHasNoSideEffectsAndMissingFallsBackToCache() throws {
    let repoA = try TempGitRepo()
    let repoB = try TempGitRepo()
    try repoA.write("only-in-a.txt", "a-only\n")
    try Data([0xFF, 0xFE]).write(to: repoB.url("bad.bin"))
    let (divergedId, missingId) = (UUID(), UUID())
    seedConversation(id: divergedId, cwd: repoB.root, title: "正本B")

    let connectorCalled = LockedBox(false)
    let wc = try restore(
      0,
      [
        WorkspaceState(
          name: "main", rootPath: repoA.root, activeTab: 0,
          tabs: [
            .terminal(cwd: repoA.root),
            .harness(cwd: repoA.root, conversationId: divergedId),
            .harness(cwd: repoA.root, conversationId: missingId),
          ])
      ],
      resumeConnector: { saved, _, _, registry in
        connectorCalled.set(true)
        return try await registry.openResumed(
          conversationId: saved.id, options: Support.makeResumeOptions())
      })
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    var scheduledSave = false
    wc.saveDelay.schedule = { _, _ in scheduledSave = true }
    let termTab = wc.current.tabs[0]
    let divergedTab = wc.current.tabs[1]
    let missingTab = wc.current.tabs[2]

    let expectation = DormantExpectation(
      tab: divergedTab, cwd: repoA.root, group: termTab.group, selected: termTab)
    // repoA にはあるが正本 repoB には無い相対パスは cannot read かつ無副作用。
    assertControlError(
      wc.controlOpenFile(tabId: divergedTab.id, path: "only-in-a.txt"), code: -32000)
    assertDormantUnchanged(
      expectation, in: wc, scheduledSave: scheduledSave, connectorCalled: connectorCalled.get())

    // 非 UTF-8 ファイルも not UTF-8 かつ無副作用。
    assertControlError(wc.controlOpenFile(tabId: divergedTab.id, path: "bad.bin"), code: -32000)
    assertDormantUnchanged(
      expectation, in: wc, scheduledSave: scheduledSave, connectorCalled: connectorCalled.get())

    // DB 未発見の休眠ハーネスはキャッシュ cwd（repoA）基準で開く。
    guard case .success = wc.controlOpenFile(tabId: missingTab.id, path: "only-in-a.txt") else {
      return XCTFail("DB 未発見時はキャッシュ cwd へフォールバックする")
    }
    XCTAssertEqual(
      missingTab.group.editor.activeDocument?.url,
      repoA.url("only-in-a.txt").resolvingSymlinksInPath())
  }
}
