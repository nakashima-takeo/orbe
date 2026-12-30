import Foundation
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessControlTests {
  private struct DormantExpectation {
    let tab: WorkspaceTab
    let cwd: String
    let group: TabGroup
    let selected: WorkspaceTab
  }

  private func recordingResumeConnector(
    _ called: LockedBox<Bool>
  ) -> SessionController.HarnessResumeConnector {
    { saved, _, _, registry in
      called.set(true)
      return try await registry.openResumed(
        conversationId: saved.id, options: Support.makeResumeOptions())
    }
  }

  private func assertDormantUnchanged(
    _ expected: DormantExpectation,
    in wc: WindowController,
    scheduledSave: Bool,
    connectorCalled: LockedBox<Bool>,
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
      wc.faces(of: expected.group).view.isEditorOpen, "失敗時はエディターを開かない", file: file, line: line)
    XCTAssertFalse(scheduledSave, "失敗時は保存予約しない", file: file, line: line)
    XCTAssertNil(
      expected.tab.harnessBody?.resumeTask, "失敗時は再開タスクを起動しない", file: file, line: line)
    nextTurn()
    XCTAssertFalse(connectorCalled.get(), "失敗時は再開接続を起動しない", file: file, line: line)
  }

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
    defer { wc.session.finalizeHarnessForTermination() }

    let relTerm = wc.workspaces[0].tabs[0]
    let relHarness = wc.workspaces[0].tabs[1]
    guard case .success = wc.controlOpenFile(tabId: relHarness.id, path: "target.txt") else {
      return XCTFail("正本 cwd からの相対パス target.txt を開ける")
    }
    XCTAssertEqual(relHarness.group.key, repoB.root)
    XCTAssertEqual(
      wc.faces(of: relHarness.group).editor.activeDocument?.url,
      repoB.url("target.txt").resolvingSymlinksInPath())
    XCTAssertTrue(wc.faces(of: relTerm.group).editor.documents.isEmpty, "旧兄弟連を汚染しない")

    let absTerm = wc.workspaces[1].tabs[0]
    let absHarness = wc.workspaces[1].tabs[1]
    guard case .success = wc.controlOpenFile(tabId: absHarness.id, path: repoA.url("in-a.txt").path)
    else {
      return XCTFail("絶対パス open_file が成功する")
    }
    XCTAssertEqual(absHarness.group.key, repoB.root)
    XCTAssertEqual(
      wc.faces(of: absHarness.group).editor.activeDocument?.url,
      repoA.url("in-a.txt").resolvingSymlinksInPath())
    XCTAssertTrue(wc.faces(of: absTerm.group).editor.documents.isEmpty, "絶対パスでも旧兄弟連を汚染しない")

    let adoptTerm = wc.workspaces[2].tabs[0]
    let adoptHarness = wc.workspaces[2].tabs[1]
    _ = try wc.faces(of: adoptTerm.group).editor.open(repoB.url("other.txt"), as: .pinned)
    guard
      case .success = wc.controlOpenFile(tabId: adoptHarness.id, path: repoB.url("target.txt").path)
    else {
      return XCTFail("既存正本連への合流 open_file が成功する")
    }
    XCTAssertTrue(adoptHarness.group === adoptTerm.group)
    XCTAssertEqual(
      wc.faces(of: adoptTerm.group).editor.activeDocument?.url,
      repoB.url("target.txt").resolvingSymlinksInPath())
  }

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
      resumeConnector: recordingResumeConnector(connectorCalled))
    try Support.trust(repoB.root, in: wc.harnessConfigStore)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    var scheduledSave = false
    wc.session.saveDelay.schedule = { _, _ in scheduledSave = true }
    let termTab = wc.current.tabs[0]
    let harnessTab = wc.current.tabs[1]

    assertControlError(
      wc.controlOpenDiff(tabId: harnessTab.id, path: repoA.url("a.txt").path, kind: .workingTree),
      code: -32000, message: "not in the tab's worktree: \(repoA.url("a.txt").path)")
    assertDormantUnchanged(
      DormantExpectation(tab: harnessTab, cwd: repoA.root, group: termTab.group, selected: termTab),
      in: wc, scheduledSave: scheduledSave, connectorCalled: connectorCalled)

    let result = wc.controlOpenDiff(
      tabId: harnessTab.id, path: repoB.url("a.txt").path, kind: .workingTree)
    guard case .success = result else {
      return XCTFail("正本 worktree の diff を受理する: \(result)")
    }
    XCTAssertNotNil(
      harnessTab.harnessBody?.resumeTask,
      "対の確認: 成功時は同期的に再開タスクが設定される（崩れると assertDormantUnchanged の同期確認が成り立たない）")
    nextTurn()
    XCTAssertTrue(
      connectorCalled.get(),
      "対の確認: 成功時は nextTurn() で再開接続が呼ばれる（崩れると assertDormantUnchanged の否定確認が成り立たない）")
    XCTAssertEqual(harnessTab.group.key, repoB.root)
    XCTAssertEqual(
      wc.faces(of: harnessTab.group).view.editor.diff?.id,
      EditorDiff.Key(root: repoB.root, path: "a.txt", kind: .workingTree))
    XCTAssertNil(wc.faces(of: termTab.group).view.editor.diff, "旧兄弟連へ diff を開かない")
  }

  func testOpenDiffInvalidPathOnDormantHarnessRejectsWithNoSideEffects() throws {
    let repoA = try TempGitRepo()
    let repoB = try TempGitRepo()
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
      resumeConnector: recordingResumeConnector(connectorCalled))
    try Support.trust(repoB.root, in: wc.harnessConfigStore)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    var scheduledSave = false
    wc.session.saveDelay.schedule = { _, _ in scheduledSave = true }
    let termTab = wc.current.tabs[0]
    let harnessTab = wc.current.tabs[1]
    let unchanged = DormantExpectation(
      tab: harnessTab, cwd: repoA.root, group: termTab.group, selected: termTab)

    let rejected: [(path: String, message: String)] = [
      ("a.txt\0extra", "invalid path: must not contain NUL"),
      (".git/config", "invalid path: .git/config"),
      (repoB.url(".git/config").path, "invalid path: .git/config"),
    ]
    for entry in rejected {
      scheduledSave = false
      assertControlError(
        wc.controlOpenDiff(tabId: harnessTab.id, path: entry.path, kind: .workingTree),
        code: -32602, message: entry.message)
      assertDormantUnchanged(
        unchanged, in: wc, scheduledSave: scheduledSave, connectorCalled: connectorCalled)
    }

    guard
      case .success = wc.controlOpenDiff(tabId: harnessTab.id, path: "a.txt", kind: .workingTree)
    else { return XCTFail("対: 正本 worktree の通常ファイルは受理し再開へ進む") }
    XCTAssertNotNil(harnessTab.harnessBody?.resumeTask)
    nextTurn()
    XCTAssertTrue(connectorCalled.get())
    XCTAssertEqual(harnessTab.group.key, repoB.root)
    XCTAssertEqual(
      wc.faces(of: harnessTab.group).view.editor.diff?.id,
      EditorDiff.Key(root: repoB.root, path: "a.txt", kind: .workingTree))
    XCTAssertNil(wc.faces(of: termTab.group).view.editor.diff)
  }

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
      resumeConnector: recordingResumeConnector(connectorCalled))
    try Support.trust(repoB.root, in: wc.harnessConfigStore)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    var scheduledSave = false
    wc.session.saveDelay.schedule = { _, _ in scheduledSave = true }
    let termTab = wc.current.tabs[0]
    let divergedTab = wc.current.tabs[1]
    let missingTab = wc.current.tabs[2]

    let expectation = DormantExpectation(
      tab: divergedTab, cwd: repoA.root, group: termTab.group, selected: termTab)
    assertControlError(
      wc.controlOpenFile(tabId: divergedTab.id, path: "only-in-a.txt"), code: -32000)
    assertDormantUnchanged(
      expectation, in: wc, scheduledSave: scheduledSave, connectorCalled: connectorCalled)

    scheduledSave = false
    assertControlError(wc.controlOpenFile(tabId: divergedTab.id, path: "bad.bin"), code: -32000)
    assertDormantUnchanged(
      expectation, in: wc, scheduledSave: scheduledSave, connectorCalled: connectorCalled)

    guard case .success = wc.controlOpenFile(tabId: missingTab.id, path: "only-in-a.txt") else {
      return XCTFail("DB 未発見時はキャッシュ cwd へフォールバックする")
    }
    XCTAssertEqual(
      wc.faces(of: missingTab.group).editor.activeDocument?.url,
      repoA.url("only-in-a.txt").resolvingSymlinksInPath())
  }

  func testAFailedOpenFileLeavesTheDocumentsOfAGroupNotYetShownUnrestored() throws {
    let repo = try TempGitRepo()
    try repo.write("saved.txt", "saved\n")
    try repo.write("other.txt", "other\n")
    try Data([0xFF, 0xFE]).write(to: repo.url("bad.bin"))
    let conversationId = UUID()
    seedConversation(id: conversationId, cwd: repo.root, title: "休眠")
    let (saved, other) = (
      repo.url("saved.txt").resolvingSymlinksInPath(),
      repo.url("other.txt").resolvingSymlinksInPath()
    )
    let wc = try restore(
      0,
      [
        WorkspaceState(
          name: "shown", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)]),
        WorkspaceState(
          name: "hidden", rootPath: repo.root, activeTab: 0,
          tabs: [.harness(cwd: repo.root, conversationId: conversationId)],
          groups: [
            GroupState(
              root: repo.root,
              editor: EditorState(documents: .init(open: [saved.path], active: saved.path)))
          ]),
      ])
    defer { wc.session.finalizeHarnessForTermination() }
    var scheduledSave = false
    wc.session.saveDelay.schedule = { _, _ in scheduledSave = true }
    let tab = wc.workspaces[1].tabs[0]

    assertControlError(wc.controlOpenFile(tabId: tab.id, path: "bad.bin"), code: -32000)

    XCTAssertTrue(wc.faces(of: tab.group).editor.documents.isEmpty, "文書を復元しない")
    XCTAssertFalse(scheduledSave, "保存を予約しない")
    guard case .success = wc.controlOpenFile(tabId: tab.id, path: "other.txt") else {
      return XCTFail("読めるファイルは開ける")
    }
    XCTAssertEqual(
      Set(wc.faces(of: tab.group).editor.documents.map(\.url)), [saved, other],
      "保存されていた文書は、連を表示したときに戻る")
  }

  func testOpenFileOnAloneDormantHarnessRejectsUnreadableDiffOnlyDocumentWithoutSideEffects() throws
  {
    let (repoA, repoB) = (try TempGitRepo(), try TempGitRepo())
    let otherDir = TestScratch.caseDir.appendingPathComponent("other-group").path
    try FileManager.default.createDirectory(atPath: otherDir, withIntermediateDirectories: true)
    try repoA.write("a.txt", "modified-in-a\n")
    try repoA.write("opened.txt", "kept-in-docs\n")
    let (diffOnlyId, docHeldId) = (UUID(), UUID())
    seedConversation(id: diffOnlyId, cwd: repoB.root, title: "diffのみ")
    seedConversation(id: docHeldId, cwd: repoB.root, title: "文書保持")

    let connectorCalled = LockedBox(false)
    let wc = try restore(
      0,
      [
        WorkspaceState(
          name: "diff-only", rootPath: repoA.root, activeTab: 0,
          tabs: [
            .terminal(cwd: otherDir), .terminal(cwd: repoA.root),
            .harness(cwd: repoA.root, conversationId: diffOnlyId),
          ]),
        WorkspaceState(
          name: "doc-held", rootPath: repoA.root, activeTab: 0,
          tabs: [.terminal(cwd: otherDir), .harness(cwd: repoA.root, conversationId: docHeldId)]),
      ],
      resumeConnector: recordingResumeConnector(connectorCalled))
    try Support.trust(repoB.root, in: wc.harnessConfigStore)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let (keepTab, siblingTerm, diffHarness) = (
      wc.workspaces[0].tabs[0], wc.workspaces[0].tabs[1], wc.workspaces[0].tabs[2]
    )
    let aURL = repoA.url("a.txt").resolvingSymlinksInPath()
    let sibling = wc.faces(of: siblingTerm.group).editor
    _ = try sibling.openDiff(.init(root: repoA.root, path: "a.txt", kind: .workingTree))
    pumpMain(
      until: { sibling.heldDocuments.contains { $0.url == aURL } }, "前提: 作業ツリー diff の文書が保持される")
    wc.session.closeTab(siblingTerm, origin: .controlAPI)
    let editor = wc.faces(of: diffHarness.group).editor
    XCTAssertNil(editor.document(at: aURL), "前提: documents 未登録")
    XCTAssertTrue(editor.heldDocuments.contains { $0.url == aURL })

    var scheduledSave = false
    wc.session.saveDelay.schedule = { _, _ in scheduledSave = true }
    try FileManager.default.removeItem(at: repoA.url("a.txt"))
    assertControlError(
      wc.controlOpenFile(tabId: diffHarness.id, path: repoA.url("a.txt").path),
      code: -32000, message: "cannot read: \(repoA.root)/a.txt")
    XCTAssertNotNil(editor.diff(on: .changes), "失敗時は旧連の diff を破棄しない")
    assertDormantUnchanged(
      .init(tab: diffHarness, cwd: repoA.root, group: diffHarness.group, selected: keepTab),
      in: wc, scheduledSave: scheduledSave, connectorCalled: connectorCalled)

    let docHarness = wc.workspaces[1].tabs[1]
    _ = try wc.faces(of: docHarness.group).editor.open(repoA.url("opened.txt"), as: .pinned)
    try FileManager.default.removeItem(at: repoA.url("opened.txt"))
    guard
      case .success = wc.controlOpenFile(tabId: docHarness.id, path: repoA.url("opened.txt").path)
    else { return XCTFail("単独連の documents 保持文書は収束して開ける") }
    XCTAssertEqual(docHarness.group.key, repoB.root)
    XCTAssertEqual(
      wc.faces(of: docHarness.group).editor.activeDocument?.url,
      repoA.url("opened.txt").resolvingSymlinksInPath())
  }
}
