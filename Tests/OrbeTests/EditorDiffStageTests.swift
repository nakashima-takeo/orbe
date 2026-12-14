import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 差分のステージ操作統合テスト——`EditorDiff.stageProgress` 境界・サブモジュール抑止・進捗リングキャッシュ・
/// `EditorDiffList` の単一選択所有と各種解除条件を検証する。
@MainActor
final class EditorDiffStageTests: OrbeTestCase {
  var repo: TempGitRepo!

  override func setUpWithError() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    repo = try TempGitRepo()
    try repo.write("a.txt", (0..<12).map { "line \($0)" }.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "init"]).isSuccess)
  }

  /// `EditorDiff.stageProgress` は `.layered` かつ `staged > 0 && unstaged > 0` のときのみ返し、
  /// 片側 0 件・`.twoWay`（純粋リネームや未ステージのみ）・バイナリでは nil を返す。
  func testStageProgressBoundaryConditions() throws {
    // 1. ステージ済み 1 ハンク ＋ 未ステージ 1 ハンク（.allChanges 3 層）→ Progress(1, 2)
    var lines = (0..<12).map { "line \($0)" }
    lines[1] = "STAGED 1"
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    lines[9] = "UNSTAGED 9"
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    let (tab, _) = makeTab()
    detachBody(tab)

    let partial = try tab.group.editor.openDiff(key("a.txt", .allChanges))
    pumpMain(until: { partial.stageProgress == DiffStageProgress(staged: 1, total: 2) }, "1/2 進捗")

    // 2. 作業ツリーのみ（.twoWay）→ nil
    let working = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    pumpMain(until: { working.content == .ready && working.appliedPlan != nil }, "2 層準備")
    XCTAssertNil(working.stageProgress, "2 層では進捗比を出さない")

    // 3. ステージ済みのみ（unstaged == 0）→ nil
    try repo.write("staged_only.txt", "only\n")
    XCTAssertTrue(repo.git(["add", "staged_only.txt"]).isSuccess)
    let stagedOnly = try tab.group.editor.openDiff(key("staged_only.txt", .allChanges))
    pumpMain(until: { stagedOnly.content == .ready && stagedOnly.appliedPlan != nil }, "片側のみ準備")
    XCTAssertNil(stagedOnly.stageProgress, "未ステージ 0 件では進捗比を出さない")

    // 4. 純粋リネームのみステージ（.twoWay 相当 / 内容差 0）→ nil
    try repo.write("ren.txt", "same\n")
    XCTAssertTrue(repo.git(["add", "ren.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "ren"]).isSuccess)
    XCTAssertTrue(repo.git(["mv", "ren.txt", "ren2.txt"]).isSuccess)
    let renamed = try tab.group.editor.openDiff(key("ren2.txt", .allChanges))
    pumpMain(until: { renamed.content == .ready && renamed.appliedPlan != nil }, "リネーム準備")
    XCTAssertNil(renamed.stageProgress, "テキスト変更 0 件の純粋リネームは nil")

    // 5. バイナリ（.unavailable(.notText)）→ nil
    try Data([0xFF, 0x00, 0xFE]).write(to: repo.url("bin.dat"))
    XCTAssertTrue(repo.git(["add", "bin.dat"]).isSuccess)
    try Data([0xFE, 0x00, 0xFF]).write(to: repo.url("bin.dat"))
    let binary = try tab.group.editor.openDiff(key("bin.dat", .allChanges))
    pumpMain(until: { binary.content == .unavailable(.notText) }, "バイナリ表示不可")
    XCTAssertNil(binary.stageProgress, "バイナリでは nil")
  }

  /// サブモジュール区画（`Subproject commit` 仮想テキスト）はガターボタン・行番号選択を抑止する。
  func testSubmoduleDiffSuppressesStageGutterAndSelection() throws {
    try repo.addSubmodule("sub")
    try repo.write("sub/t.txt", "dirty\n")
    let (tab, _) = makeTab()
    detachBody(tab)

    let diff = try tab.group.editor.openDiff(key("sub", .workingTree))
    pumpMain(until: { diff.content == .ready && diff.appliedPlan != nil }, "サブモジュール準備")
    XCTAssertTrue(diff.source.isSubmodule, "一次事実でサブモジュール判定")
    XCTAssertTrue(diff.gutterActions.isEmpty, "サブモジュールにはガターボタンを出さない")
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    XCTAssertFalse(surface.rows.hasNumberSelect, "サブモジュールには行番号選択を付けない")
    XCTAssertNil(diff.stageProgress)
  }

  /// 進捗リングの 60 段階量子化・境界保護・同一バケット `NSImage` キャッシュ参照同一性を検証する。
  func testProgressRingQuantizationAndCaching() throws {
    XCTAssertNil(DiffHeaderGlyphs.progressRingBucket(for: .init(staged: 0, total: 0)))
    XCTAssertNil(DiffHeaderGlyphs.progressRingBucket(for: .init(staged: 0, total: 3)))
    XCTAssertNil(DiffHeaderGlyphs.progressRingBucket(for: .init(staged: 3, total: 3)))
    XCTAssertEqual(DiffHeaderGlyphs.progressRingBucket(for: .init(staged: 1, total: 1000)), 1)
    XCTAssertEqual(DiffHeaderGlyphs.progressRingBucket(for: .init(staged: 999, total: 1000)), 59)
    XCTAssertEqual(DiffHeaderGlyphs.progressRingBucket(for: .init(staged: 1, total: 2)), 30)

    let imgA = try XCTUnwrap(DiffHeaderGlyphs.progressRing(for: .init(staged: 1, total: 2)))
    let imgB = try XCTUnwrap(DiffHeaderGlyphs.progressRing(for: .init(staged: 2, total: 4)))
    XCTAssertTrue(imgA === imgB, "同じ量子化バケットは同一 NSImage 参照を返す")
    XCTAssertEqual(imgA.size, NSSize(width: 16, height: 16))
    XCTAssertNil(DiffHeaderGlyphs.progressRing(for: .init(staged: 0, total: 2)))
  }

  /// 一覧の単一 `lineSelection` 排他所有と、スクロールアウトしても選択区画が `wanted` に保たれることを検証する。
  func testDiffListSingleSelectionExclusivityAndWantedRetention() throws {
    let base = EditorSurfaces(queriesRoot: nil)
    let keys = (0..<40).map { EditorDiff.Key(root: "/work", path: "f\($0).swift", kind: .staged) }
    let list = try EditorDiffList(
      shape: .files, files: keys, usesActionGutter: true, surfaces: base,
      documentStack: { _ in preconditionFailure("staged diff は文書を使わない") },
      makeDiff: { EditorDiff(id: $0, source: FixedStageSource(), surfaces: base) })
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

    let diff0 = try XCTUnwrap(list.prepared[keys[0]])
    let diff1 = try XCTUnwrap(list.prepared[keys[1]])
    let surf0 = try XCTUnwrap(diff0.newSurface)
    let surf1 = try XCTUnwrap(diff1.newSurface)

    diff0.surface(
      surf0, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.staged.rawValue))
    XCTAssertEqual(list.lineSelection?.key, keys[0])
    XCTAssertEqual(list.lineSelection?.newLines, [0])

    // 別ファイル選択で排他切替
    diff1.surface(
      surf1, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.staged.rawValue))
    XCTAssertEqual(list.lineSelection?.key, keys[1], "一覧全体で 1 ファイルのみ選択")

    // 遠くへスクロールアウトして nearby から外れても選択区画 keys[1] は wanted・prepared に残る
    stack.scroll(toSection: AnyHashable(keys[39]))
    stack.place.flush()
    pumpMain(until: { !list.stack.nearbySections.contains(AnyHashable(keys[1])) })
    XCTAssertTrue(list.wanted.contains(keys[1]), "選択中区画はスクロールアウトしても wanted に残る")
    XCTAssertNotNil(list.prepared[keys[1]], "選択中区画は破棄されない")

    // 解除すると wanted から外れて手放される
    list.clearLineSelection()
    XCTAssertFalse(list.wanted.contains(keys[1]))
    XCTAssertNil(list.prepared[keys[1]])
  }

  /// `stack(_:didInteractWithBodyOf:)` で並列左面・非 `keySection` 区画から選択が解除され、
  /// ガターボタン押下やスクロールでは解除されないことを検証する。
  func testDiffListSelectionClearsOnBodyInteractionAndPreservesOnGutter() throws {
    let fixture = try makeTwoSectionSideList()
    defer { fixture.list.close() }
    let diffA = try XCTUnwrap(fixture.list.prepared[fixture.keyA])
    let diffB = try XCTUnwrap(fixture.list.prepared[fixture.keyB])
    let rightA = try XCTUnwrap(diffA.newSurface)
    let leftA = try XCTUnwrap(diffA.oldSurface)
    let rightB = try XCTUnwrap(diffB.newSurface)

    func selectA() {
      diffA.surface(
        rightA, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.staged.rawValue))
      XCTAssertEqual(fixture.list.lineSelection?.key, fixture.keyA)
    }

    selectA()
    fixture.list.stack(fixture.stack, didInteractWithBodyOf: leftA)
    XCTAssertNil(fixture.list.lineSelection, "並列左面の本文操作で解除")

    selectA()
    fixture.list.stack(fixture.stack, didInteractWithBodyOf: rightB)
    XCTAssertNil(fixture.list.lineSelection, "非 keySection 区画の本文操作で解除")

    selectA()
    var fired: [DiffStageAction] = []
    fixture.list.onStageAction = { _, action in fired.append(action) }
    diffA.surface(leftA, didPressGutterButton: 0)
    XCTAssertEqual(fired.count, 1)
    XCTAssertNotNil(fixture.list.lineSelection, "ガターボタン押下自体では解除しない")
    fixture.stack.adjustScroll(by: 10)
    XCTAssertNotNil(fixture.list.lineSelection, "スクロールでは解除しない")
  }

  /// 折りたたみ・`RowPlan` 変化・`setFiles` からの脱落で選択が解除されることを検証する。
  func testDiffListSelectionClearsOnCollapsePlanChangeAndDrop() throws {
    let fixture = try makeTwoSectionSideList()
    defer { fixture.list.close() }
    let diffA = try XCTUnwrap(fixture.list.prepared[fixture.keyA])

    diffA.surface(
      try XCTUnwrap(diffA.newSurface),
      didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.staged.rawValue))
    fixture.list.setCollapsed(true, of: fixture.keyA)
    XCTAssertNil(fixture.list.lineSelection, "対象区画の折りたたみで解除")
    fixture.list.setCollapsed(false, of: fixture.keyA)
    pumpMain(until: { fixture.list.prepared[fixture.keyA]?.newSurface != nil })

    let reopenedA = try XCTUnwrap(fixture.list.prepared[fixture.keyA])
    reopenedA.surface(
      try XCTUnwrap(reopenedA.newSurface),
      didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.staged.rawValue))
    XCTAssertNotNil(fixture.list.lineSelection)
    fixture.sourceA.update(old: "o0\no1\n", new: "n0\nn1\nn2\n")
    pumpMain(until: { fixture.list.lineSelection == nil }, "RowPlan 変化で解除")

    reopenedA.surface(
      try XCTUnwrap(reopenedA.newSurface),
      didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.staged.rawValue))
    XCTAssertNotNil(fixture.list.lineSelection)
    fixture.list.setFiles([fixture.keyB])
    XCTAssertNil(fixture.list.lineSelection, "setFiles からの脱落で解除")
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

  private struct TwoSectionSideFixture {
    let list: EditorDiffList
    let stack: MetalSurfaceStack
    let keyA: EditorDiff.Key
    let keyB: EditorDiff.Key
    let sourceA: MutableStageSource
  }

  private func makeTwoSectionSideList() throws -> TwoSectionSideFixture {
    let base = EditorSurfaces(queriesRoot: nil)
    let keyA = EditorDiff.Key(root: "/work", path: "a.swift", kind: .staged)
    let keyB = EditorDiff.Key(root: "/work", path: "b.swift", kind: .staged)
    let sourceA = MutableStageSource(old: "o0\no1\n", new: "n0\nn1\n")
    let sourceB = MutableStageSource(old: "x0\n", new: "y0\n")
    let list = try EditorDiffList(
      shape: .files, files: [keyA, keyB], usesActionGutter: true, surfaces: base,
      documentStack: { _ in preconditionFailure("staged") },
      makeDiff: {
        EditorDiff(id: $0, source: $0 == keyA ? sourceA : sourceB, surfaces: base)
      })
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.viewStateDidChange(
      size: CGSize(width: 1100, height: 500), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    list.present(.side, widths: DiffSideSplit.Widths(left: 524, right: 524))
    list.prepareToShow()
    pumpMain(until: {
      list.prepared[keyA]?.oldSurface != nil && list.prepared[keyB]?.newSurface != nil
    })
    return TwoSectionSideFixture(
      list: list, stack: stack, keyA: keyA, keyB: keyB, sourceA: sourceA)
  }

  // MARK: - 足場

  func makeTab(width: CGFloat = 900, height: CGFloat = 500) -> (TerminalTab, NSWindow) {
    let surfaces = EditorSurfaces(queriesRoot: nil, language: { .ja }, style: EditorStyle.make)
    let tab = TerminalTab.alone(cwd: repo.root, editorSurfaces: surfaces)
    let window = hostEditor(tab, width: width, height: height)
    tab.group.view.editor.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    addTeardownBlock { withExtendedLifetime(tab) {} }
    return (tab, window)
  }

  func detachBody(_ tab: TerminalTab) {
    tab.group.view.editor.scm.onChangesDidApply = { _, _ in }
  }

  func key(_ path: String, _ kind: EditorDiff.Kind) -> EditorDiff.Key {
    EditorDiff.Key(root: repo.root, path: path, kind: kind)
  }
}

@MainActor
private final class FixedStageSource: EditorDiffSource {
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  var isCaughtUp: Bool { true }
  func resolve() -> EditorDiff.Resolution {
    .revisionsReplacing(EditorDiff.SideTexts(old: "a\nb\n", new: "A\nB\n"))
  }
}

@MainActor
private final class MutableStageSource: EditorDiffSource {
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  var isCaughtUp: Bool { true }
  private var old: String?
  private var new: String?

  init(old: String?, new: String?) {
    self.old = old
    self.new = new
  }

  func update(old: String?, new: String?) {
    self.old = old
    self.new = new
    onChange?(.material)
  }

  func resolve() -> EditorDiff.Resolution {
    .revisionsReplacing(EditorDiff.SideTexts(old: old, new: new))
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
