import AppKit
import OrbeEditorCore
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffStageTests {
  func testDiffListRefreshesHeaderOnlyWhenStageProgressChanges() throws {
    let base = EditorSurfaces(queriesRoot: nil)
    let key = EditorDiff.Key(root: "/work", path: "mix.swift", kind: .allChanges)
    let source = MutableLayeredSource(
      head: "0\n1\n2\n3\n4\n5\n6\n7\n", index: "0\nS\n2\n3\n4\n5\n6\n7\n",
      work: "0\nS\n2\n3\n4\n5\nU\n7\n")
    let list = try EditorDiffList(
      shape: .files, files: [key], usesActionGutter: true, surfaces: base,
      documentStack: { _ in preconditionFailure("revisions") },
      makeDiff: { EditorDiff(id: $0, source: source, surfaces: base) })
    defer { list.close() }
    var deriveCount = 0
    list.headerFacts = { fileKey, diff, _ in
      deriveCount += 1
      return DiffHeaderFacts(
        header: DiffFileHeader(fileKey, facts: .changes(nil, usesDocument: true), mark: .none),
        lineCounts: nil, navigation: nil, unresolvedCount: 0,
        stageState: .partial(diff?.stageProgress, canStage: true))
    }
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 400), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    list.present(.inline, widths: DiffSideSplit.Widths(left: 374, right: 374))
    list.prepareToShow()
    pumpMain(until: { list.prepared[key]?.stageProgress == DiffStageProgress(staged: 1, total: 2) })
    XCTAssertEqual(
      list.header(of: key)?.value?.stageState,
      .partial(DiffStageProgress(staged: 1, total: 2), canStage: true))
    let countAfterFirst = deriveCount

    let firstPlan = list.prepared[key]?.applied?.plan
    source.update(
      head: "0\n1\n2\n3\n4\n5\n6\n7\n", index: "0\nS\n2\n3\n4\n5\n6\n7\n",
      work: "0\nS\n2\n3\n4\n5\nU2\nU3\n7\n")
    pumpMain(until: { list.prepared[key]?.applied?.plan != firstPlan })
    XCTAssertEqual(list.prepared[key]?.stageProgress, DiffStageProgress(staged: 1, total: 2))
    XCTAssertEqual(deriveCount, countAfterFirst, "進捗比が不変なら見出しを更新しない")

    source.update(
      head: "0\n1\n2\n3\n4\n5\n6\n7\n", index: "0\nS\n2\n3\n4\n5\n6\n7\n",
      work: "0\nS\n2\n3\nU1\n5\nU2\nU3\n7\n")
    pumpMain(until: {
      list.header(of: key)?.value?.stageState
        == .partial(DiffStageProgress(staged: 1, total: 3), canStage: true)
    })
    XCTAssertEqual(deriveCount, countAfterFirst + 1)
  }

  func testHeaderStageStateDerivationAndFileActions() throws {
    try repo.write("untracked.txt", "u\n")
    try repo.write("a.txt", "CHANGED\nline 1\n")
    try repo.addSubmodule("sub")
    try repo.write("sub/dirty.txt", "d\n")
    let (tab, _) = makeTab(width: 900, height: 500)
    let pane = tab.group.view.editor
    pane.scm.isLive = true
    pane.scm.isShown = true
    pumpMain(
      until: {
        Set(pane.scm.changes.changes.map(\.path)).isSuperset(of: ["a.txt", "untracked.txt", "sub"])
      }, "変更検知")

    XCTAssertEqual(
      pane.stageState(for: key("sub", .allChanges), diff: nil),
      .unstaged(canStage: false, canDiscard: false))
    XCTAssertEqual(
      pane.stageState(for: key("a.txt", .workingTree), diff: nil),
      .unstaged(canStage: true, canDiscard: true))
    XCTAssertNil(pane.stageState(for: key("a.txt", .staged), diff: nil), "未ステージのみの staged 画面は nil")
    XCTAssertNil(pane.stageState(for: key("nonexistent.txt", .allChanges), diff: nil))

    pane.headerDidPress(key("a.txt", .allChanges), .stageFile)
    pumpMain(until: { pane.scm.changes.staged.map(\.path) == ["a.txt"] }, "見出しからファイルステージ")
    XCTAssertEqual(pane.stageState(for: key("a.txt", .staged), diff: nil), .staged)
    pane.headerDidPress(key("a.txt", .allChanges), .unstageFile)
    pumpMain(until: { pane.scm.changes.staged.isEmpty }, "見出しからファイル解除")

    pane.headerDidPress(key("a.txt", .allChanges), .discardFile)
    XCTAssertTrue(pane.confirm.isShown, "追跡ファイルのファイル単位破棄は確認ダイアログを出す")
    pane.confirm.close(.escape)

    pane.headerDidPress(key("untracked.txt", .allChanges), .discardFile)
    XCTAssertFalse(pane.confirm.isShown, "未追跡のみのファイル単位破棄は確認なしでゴミ箱へ移す")
    pumpMain(
      until: { !FileManager.default.fileExists(atPath: self.repo.url("untracked.txt").path) },
      "未追跡ファイルがゴミ箱へ移動")
  }

  func testConflictedFileHeaderSuppressesStageStateAndStageAction() throws {
    XCTAssertTrue(repo.git(["checkout", "-qb", "side"]).isSuccess)
    try repo.write("a.txt", "SIDE\nline 1\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "side"]).isSuccess)
    XCTAssertTrue(repo.git(["checkout", "-q", "main"]).isSuccess)
    try repo.write("a.txt", "MAIN\nline 1\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "main"]).isSuccess)
    _ = repo.git(["merge", "side"])

    let (tab, _) = makeTab(width: 900, height: 500)
    let pane = tab.group.view.editor
    pane.scm.isLive = true
    pane.scm.isShown = true
    pumpMain(
      until: { pane.scm.changes.file(in: .changes, path: "a.txt")?.isConflicted == true },
      "競合ファイル検知")

    XCTAssertNil(pane.stageState(for: key("a.txt", .allChanges), diff: nil))
    XCTAssertNil(pane.stageState(for: key("a.txt", .workingTree), diff: nil))
    XCTAssertNil(pane.stageState(for: key("a.txt", .staged), diff: nil))

    pane.headerDidPress(key("a.txt", .allChanges), .stageFile)
    pumpMain(until: { pane.scm.control.operations.isEmpty }, "操作開始なし")
    XCTAssertTrue(
      pane.scm.changes.file(in: .changes, path: "a.txt")?.isConflicted == true,
      "競合ファイルへの .stageFile は抑止されステージされない")
    XCTAssertNil(pane.scm.changes.file(in: .staged, path: "a.txt"))
  }

  func testSelectionBannerDegradesInNarrowWidthWithoutClippingButtons() throws {
    let state = DiffSelectionBannerState()
    state.bucket = .unstaged
    state.count = 12
    let l10n = LocalizationStore(language: .ja)
    let fontResolver = ChromeFontResolver()
    let height = Theme.Layout.editorDiffSelectionBanner

    func fittedWidth(proposed: CGFloat, bucket: DiffStageBucket) -> CGFloat {
      state.bucket = bucket
      let banner = DiffSelectionBanner(
        state: state, localization: l10n, fontResolver: fontResolver,
        onAction: { _ in }, onClear: {})
      let measured = banner.content
        .environment(\.localization, l10n)
        .environment(\.chromeFontResolver, fontResolver)
      return NSHostingController(rootView: measured)
        .sizeThatFits(in: NSSize(width: proposed, height: height)).width
    }

    let wideWidth = fittedWidth(proposed: 600, bucket: .unstaged)
    XCTAssertLessThan(wideWidth, 600)

    let mediumProposed = wideWidth - 20
    let mediumWidth = fittedWidth(proposed: mediumProposed, bucket: .unstaged)
    XCTAssertLessThanOrEqual(mediumWidth, mediumProposed + 0.5, "中幅で件数省略へ縮退し右端超過しない")
    XCTAssertLessThan(mediumWidth, wideWidth - 10, "件数省略で実際に幅が縮んでいる")

    let narrowProposed: CGFloat = 230
    let narrowWidth = fittedWidth(proposed: narrowProposed, bucket: .unstaged)
    XCTAssertLessThanOrEqual(narrowWidth, narrowProposed + 0.5, "極狭幅 230pt でも右端超過・クリップしない")
    XCTAssertLessThan(narrowWidth, mediumWidth - 5, "主ボタン末尾省略でさらに縮退する")

    let stagedNarrow = fittedWidth(proposed: 200, bucket: .staged)
    XCTAssertLessThanOrEqual(stagedNarrow, 200.5, "staged バナーも狭幅 200pt で右端超過しない")
  }

  func testPullRequestAndFilesHaveNoStageGutterBannerOrSelectionRegression() throws {
    let queries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queries, in: TestScratch.caseDir)
    let prWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1400, height: 700), styleMask: [.borderless],
      backing: .buffered, defer: false)
    prWindow.contentView = scene.pane
    defer {
      prWindow.contentView = nil
      scene.cleanup()
      scene.group.editor.closeDiff(on: .pullRequest)
    }
    scene.pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    scene.pane.layoutSubtreeIfNeeded()
    pumpMain(until: { scene.isReady && scene.pane.diffList != nil }, "PR 概要一覧準備")
    let prList = try XCTUnwrap(scene.pane.diffList)
    XCTAssertFalse(prList.usesActionGutter, "PR 一覧は操作ガターを使わない")
    XCTAssertEqual(prList.layout.divider.style, .line, "PR 並列境は 1px .line 様式を維持")
    XCTAssertEqual(prList.layout.divider.width, Theme.Stroke.hairline)
    XCTAssertEqual(prList.layout.divider.hitWidth, Theme.Layout.editorDiffDividerHandle)
    XCTAssertEqual(prList.layout.divider.highlight?.width, Theme.Layout.editorResizeHighlight)
    XCTAssertEqual(prList.layout.divider.highlight?.color, Theme.Color.accentPrimary)
    let firstFile = try XCTUnwrap(prList.files.first)
    XCTAssertNil(scene.pane.stageState(for: firstFile, diff: nil), "PR 見出しの stageState は常に nil")
    try scene.pane.openDiff(firstFile)
    pumpMain(until: { scene.pane.diff?.applied?.plan != nil }, "PR 個別 diff 準備")
    let prDiff = try XCTUnwrap(scene.pane.diff)
    let prSingleList = try XCTUnwrap(scene.pane.diffList)
    XCTAssertFalse(prSingleList.usesActionGutter)
    XCTAssertEqual(prSingleList.layout.divider.style, .line)
    XCTAssertFalse(prDiff.usesStageGutter)
    XCTAssertTrue(prDiff.gutterActions.isEmpty)
    XCTAssertNil(prDiff.stageProgress)
    let prSurface = try XCTUnwrap(prDiff.newSurface as? MetalTextSurface)
    XCTAssertNil(prSurface.presentation.actionGutter)
    XCTAssertFalse(prSurface.rows.hasNumberSelect)

    try repo.write("a.txt", "CHANGED\nline 1\n")
    let (tab, _) = makeTab(width: 900, height: 500)
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { diff.content == .ready && diff.applied?.plan != nil })
    diff.surface(
      try XCTUnwrap(diff.newSurface),
      didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertFalse(pane.selectionBannerHost.isHidden, "前提: Changes でバナー表示中")
    let doc = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    tab.group.editor.selectScreen(.files)
    pane.layoutSubtreeIfNeeded()
    XCTAssertTrue(pane.selectionBannerHost.isHidden, "Files 画面では選択バナーを出さない")
    let docSurface = try XCTUnwrap(doc.surface as? MetalTextSurface)
    XCTAssertNil(docSurface.presentation.actionGutter, "Files のコード面へ操作ガターが漏れない")
  }
}

@MainActor
private final class MutableLayeredSource: EditorDiffSource {
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  var isCaughtUp: Bool { true }
  private var spec: EditorDiff.LayeredRevisions

  init(head: String?, index: String?, work: String?) {
    spec = EditorDiff.LayeredRevisions(head: head, index: index, worktree: work)
  }

  func update(head: String?, index: String?, work: String?) {
    spec = EditorDiff.LayeredRevisions(head: head, index: index, worktree: work)
    onChange?(.material)
  }

  func resolve() -> EditorDiff.Resolution { .layeredRevisions(spec) }
}
