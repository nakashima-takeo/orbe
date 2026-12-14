import AppKit
import OrbeEditorCore
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 差分一覧の見出し進捗キャッシュ更新・画面外選択区画の手放し・見出し状態導出とファイル単位操作・
/// PR / Files 画面の非退行を検証する。
extension EditorDiffStageTests {
  /// 画面外で選択保持中の区画が `onPlanChange` で解除された直後、`wanted`/`prepared` から手放される。
  func testOffscreenSelectedSectionIsReleasedWhenPlanChangeClearsSelection() throws {
    let base = EditorSurfaces(queriesRoot: nil)
    let keys = (0..<40).map { EditorDiff.Key(root: "/work", path: "f\($0).swift", kind: .staged) }
    let source1 = MutableStageSource(old: "a\nb\n", new: "A\nB\n")
    let list = try EditorDiffList(
      shape: .files, files: keys, usesActionGutter: true, surfaces: base,
      documentStack: { _ in preconditionFailure("staged") },
      makeDiff: {
        EditorDiff(id: $0, source: $0 == keys[1] ? source1 : FixedStageSource(), surfaces: base)
      })
    defer { list.close() }
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 300), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    list.present(.inline, widths: DiffSideSplit.Widths(left: 374, right: 374))
    list.prepareToShow()
    pumpMain(until: {
      list.prepared[keys[0]]?.appliedPlan != nil && list.prepared[keys[1]]?.appliedPlan != nil
    })
    XCTAssertNotEqual(list.keySection, keys[1], "前提: keys[1] は keySection ではなく行選択のみで保持される")

    let diff1 = try XCTUnwrap(list.prepared[keys[1]])
    diff1.surface(
      try XCTUnwrap(diff1.newSurface),
      didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.staged.rawValue))
    stack.scroll(toSection: AnyHashable(keys[39]))
    stack.place.flush()
    pumpMain(until: { !list.stack.nearbySections.contains(AnyHashable(keys[1])) })
    XCTAssertNotNil(list.prepared[keys[1]], "前提: 選択中は画面外でも保持")

    source1.update(old: "a\nb\n", new: "A\nB\nC\n")
    pumpMain(until: { list.lineSelection == nil }, "RowPlan 変化で選択解除")
    XCTAssertNil(list.prepared[keys[1]], "選択解除された画面外区画は prepared から手放される")
  }

  /// `onPlanChange` 時に進捗比キャッシュを比較し、変化したときだけ見出しを更新することを検証する。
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
      list.headers[key]?.value?.stageState,
      .partial(DiffStageProgress(staged: 1, total: 2), canStage: true))
    let countAfterFirst = deriveCount

    // ハンク数が 1/2 のまま行長が変わって RowPlan が変化しても、進捗比不変のため見出し再導出しない
    let firstPlan = list.prepared[key]?.appliedPlan
    source.update(
      head: "0\n1\n2\n3\n4\n5\n6\n7\n", index: "0\nS\n2\n3\n4\n5\n6\n7\n",
      work: "0\nS\n2\n3\n4\n5\nU2\nU3\n7\n")
    pumpMain(until: { list.prepared[key]?.appliedPlan != firstPlan })
    XCTAssertEqual(list.prepared[key]?.stageProgress, DiffStageProgress(staged: 1, total: 2))
    XCTAssertEqual(deriveCount, countAfterFirst, "進捗比が不変なら見出しを更新しない")

    // 未ステージハンクが増えて 1/3 へ変わると見出しが再導出される
    source.update(
      head: "0\n1\n2\n3\n4\n5\n6\n7\n", index: "0\nS\n2\n3\n4\n5\n6\n7\n",
      work: "0\nS\n2\n3\nU1\n5\nU2\nU3\n7\n")
    pumpMain(until: {
      list.headers[key]?.value?.stageState
        == .partial(DiffStageProgress(staged: 1, total: 3), canStage: true)
    })
    XCTAssertEqual(deriveCount, countAfterFirst + 1)
  }

  /// 見出し `stageState(for:diff:)` の全画面・競合・サブモジュール導出と、`headerDidPress` の
  /// `.stageFile` / `.unstageFile` / `.discardFile`（ゴミ箱確認なし vs index 戻し確認あり）を検証する。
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

    // サブモジュール（中身のみ変更）: canStage == false, canDiscard == false
    XCTAssertEqual(
      pane.stageState(for: key("sub", .allChanges), diff: nil),
      .unstaged(canStage: false, canDiscard: false))
    XCTAssertEqual(
      pane.stageState(for: key("a.txt", .workingTree), diff: nil),
      .unstaged(canStage: true, canDiscard: true))
    XCTAssertNil(pane.stageState(for: key("a.txt", .staged), diff: nil), "未ステージのみの staged 画面は nil")
    XCTAssertNil(pane.stageState(for: key("nonexistent.txt", .allChanges), diff: nil))

    // 見出しのファイル単位操作: stageFile → staged 状態、unstageFile → unstaged 状態
    pane.headerDidPress(key("a.txt", .allChanges), .stageFile)
    pumpMain(until: { pane.scm.changes.staged.map(\.path) == ["a.txt"] }, "見出しからファイルステージ")
    XCTAssertEqual(pane.stageState(for: key("a.txt", .staged), diff: nil), .staged)
    pane.headerDidPress(key("a.txt", .allChanges), .unstageFile)
    pumpMain(until: { pane.scm.changes.staged.isEmpty }, "見出しからファイル解除")

    // 見出しのファイル単位破棄: 追跡ファイルは確認あり、未追跡（ゴミ箱行きのみ）は確認なしで実行
    pane.headerDidPress(key("a.txt", .allChanges), .discardFile)
    XCTAssertTrue(pane.confirm.isShown, "追跡ファイルのファイル単位破棄は確認ダイアログを出す")
    pane.confirm.close(.escape)

    pane.headerDidPress(key("untracked.txt", .allChanges), .discardFile)
    XCTAssertFalse(pane.confirm.isShown, "未追跡のみのファイル単位破棄は確認なしでゴミ箱へ移す")
    pumpMain(
      until: { !FileManager.default.fileExists(atPath: self.repo.url("untracked.txt").path) },
      "未追跡ファイルがゴミ箱へ移動")
  }

  /// マージ競合ファイルは全種別で `stageState == nil` となり、`headerDidPress(.stageFile)` も抑止される。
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

  /// `MetalSurfaceStack` 結合: `.partial` 見出しの `−` を押下直後に `.unstaged` の `↶` が同座標へ現れても、
  /// ポインタ離脱前はホバー強調・連打押下を抑止し、枠外離脱後に復帰する。
  func testHeaderUnstageGuardBlocksRapidClickOnSwappedDiscardInStack() throws {
    let base = EditorSurfaces(queriesRoot: nil)
    let fileKey = EditorDiff.Key(root: "/work", path: "a.swift", kind: .allChanges)
    var stageState: DiffHeaderStageState = .partial(
      DiffStageProgress(staged: 1, total: 2), canStage: true)
    let header = DiffFileHeader(
      fileKey, facts: .changes(nil, usesDocument: true), mark: .none)
    var pressed: [DiffHeaderControl] = []
    let zone = DiffHeaderZone {
      DiffHeaderValue(
        header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        stageState: stageState, isPullRequest: false, collapsed: false, rulesTop: false,
        language: .ja)
    }
    let stack = try XCTUnwrap(base.makeStack(.thumbs) as? MetalSurfaceStack)
    defer { stack.close() }
    zone.redraw = { stack.redrawZone($0) }
    zone.onPress = { pressed.append($0) }
    stack.viewStateDidChange(
      size: CGSize(width: 900, height: 300), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.setSections(
      [
        StackSection(
          id: AnyHashable(fileKey),
          header: StackSection.Header(zone: zone, height: Theme.Layout.editorDiffHeader),
          body: .none)
      ], layout: StackLayout())
    stack.place.flush()

    // `−` ボタンの中心座標を取得しホバー＆押下
    let unstageFrame = try XCTUnwrap(
      zone.picture(width: 900).layers.flatMap(\.layer.elements).compactMap { element -> CGRect? in
        guard case .button(let b) = element, b.id == AnyHashable(DiffHeaderControl.unstageFile)
        else { return nil }
        return b.frame
      }.first)
    let point = CGPoint(x: unstageFrame.midX, y: unstageFrame.midY)
    stack.hover(at: point)
    XCTAssertEqual(zone.hovered, .unstageFile)
    let dummyEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    XCTAssertTrue(stack.mouseDown(dummyEvent, at: point))
    XCTAssertTrue(stack.mouseUp(at: point))
    XCTAssertEqual(pressed, [.unstageFile])

    // 見出しを `.unstaged(canDiscard: true)` へ差し替え（`↶` が同一座標へ出現）
    stageState = .unstaged(canStage: true, canDiscard: true)
    zone.update(zone.derive())
    stack.hover(at: point)
    XCTAssertNil(zone.hovered, "同座標の `↶` に差し替わっても離脱前はホバー強調しない")
    XCTAssertTrue(stack.mouseDown(dummyEvent, at: point))
    XCTAssertTrue(stack.mouseUp(at: point))
    XCTAssertEqual(pressed, [.unstageFile], "同座標での連続クリックで誤破棄しない")

    // ポインタを枠外へ移してから戻すと通常通りホバー・押下できる
    stack.hover(at: CGPoint(x: 10, y: 10))
    stack.hover(at: point)
    XCTAssertEqual(zone.hovered, .discardFile)
    XCTAssertTrue(stack.mouseDown(dummyEvent, at: point))
    XCTAssertTrue(stack.mouseUp(at: point))
    XCTAssertEqual(pressed, [.unstageFile, .discardFile])
  }

  /// 行選択バナーは狭幅ウィンドウで `summaryTitle` 省略→主ボタン末尾省略へ段階縮退し、
  /// 「破棄」「選択を解除」を含む操作ボタンが幅を超過・クリップせず収まる。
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

    // 1. 通常幅（600pt）→ 第 1 候補（件数＋主ボタン＋破棄＋選択を解除）の自然幅
    let wideWidth = fittedWidth(proposed: 600, bucket: .unstaged)
    XCTAssertLessThan(wideWidth, 600)

    // 2. 中幅（通常自然幅より少し狭い）→ 第 2 候補（件数省略）へ縮退し提案幅内に収まる
    let mediumProposed = wideWidth - 20
    let mediumWidth = fittedWidth(proposed: mediumProposed, bucket: .unstaged)
    XCTAssertLessThanOrEqual(mediumWidth, mediumProposed + 0.5, "中幅で件数省略へ縮退し右端超過しない")
    XCTAssertLessThan(mediumWidth, wideWidth - 10, "件数省略で実際に幅が縮んでいる")

    // 3. 極狭幅（第 2 候補よりさらに狭い 230pt）→ 第 3 候補（主ボタン末尾省略）へ縮退し、
    // 「破棄」「選択を解除」を保持したまま提案幅内に収まる
    let narrowProposed: CGFloat = 230
    let narrowWidth = fittedWidth(proposed: narrowProposed, bucket: .unstaged)
    XCTAssertLessThanOrEqual(narrowWidth, narrowProposed + 0.5, "極狭幅 230pt でも右端超過・クリップしない")
    XCTAssertLessThan(narrowWidth, mediumWidth - 5, "主ボタン末尾省略でさらに縮退する")

    // 4. staged（破棄ボタンなし）でも狭幅 200pt で超過しない
    let stagedNarrow = fittedWidth(proposed: 200, bucket: .staged)
    XCTAssertLessThanOrEqual(stagedNarrow, 200.5, "staged バナーも狭幅 200pt で右端超過しない")
  }

  /// PR 画面（概要一覧＋並列 1px `.line` 境・操作ガターなし）と Files 画面（選択バナー非表示・コード見え方維持）の非退行。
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
    pumpMain(until: { scene.pane.diff?.appliedPlan != nil }, "PR 個別 diff 準備")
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

    // Files 画面へ切り替えたとき、選択バナーは非表示でコード面の actionGutter は nil のまま
    try repo.write("a.txt", "CHANGED\nline 1\n")
    let (tab, _) = makeTab(width: 900, height: 500)
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { diff.content == .ready && diff.appliedPlan != nil })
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
