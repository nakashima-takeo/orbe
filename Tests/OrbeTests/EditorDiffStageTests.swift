import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 差分のステージ操作統合テスト——`EditorDiff.stageProgress` 境界・サブモジュール抑止・
/// `EditorDiffList` の単一選択所有と各種解除条件を検証する。
///
/// 壊れると何が起きるか。メタデータ変更混在やバイナリで進捗リングが誤表示・クラッシュする、サブモジュールで
/// 押せないガター操作が出る、スクロールアウトで選択バナー操作が空振りする、折りたたみ・脱落後に古い選択が残る。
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
    pumpMain(until: { working.isCaughtUp }, "2 層準備")
    XCTAssertNil(working.stageProgress, "2 層では進捗比を出さない")

    // 3. ステージ済みのみ（unstaged == 0）→ nil
    try repo.write("staged_only.txt", "only\n")
    XCTAssertTrue(repo.git(["add", "staged_only.txt"]).isSuccess)
    let stagedOnly = try tab.group.editor.openDiff(key("staged_only.txt", .allChanges))
    pumpMain(until: { stagedOnly.isCaughtUp }, "片側のみ準備")
    XCTAssertNil(stagedOnly.stageProgress, "未ステージ 0 件では進捗比を出さない")

    // 4. 純粋リネームのみステージ（.twoWay 相当 / 内容差 0）→ nil
    try repo.write("ren.txt", "same\n")
    XCTAssertTrue(repo.git(["add", "ren.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "ren"]).isSuccess)
    XCTAssertTrue(repo.git(["mv", "ren.txt", "ren2.txt"]).isSuccess)
    let renamed = try tab.group.editor.openDiff(key("ren2.txt", .allChanges))
    pumpMain(until: { renamed.isCaughtUp }, "リネーム準備")
    guard case .twoWay(let renamedHunks, _)? = renamed.applied?.plan else {
      return XCTFail("純粋リネームは .twoWay になる")
    }
    XCTAssertTrue(renamedHunks.isEmpty, "純粋リネームはテキスト変更 0 件")
    XCTAssertNil(renamed.stageProgress, "テキスト変更 0 件の純粋リネームは nil")

    // 5. バイナリ（.unavailable(.notText)）→ nil
    try Data([0xFF, 0x00, 0xFE]).write(to: repo.url("bin.dat"))
    XCTAssertTrue(repo.git(["add", "bin.dat"]).isSuccess)
    try Data([0xFE, 0x00, 0xFF]).write(to: repo.url("bin.dat"))
    let binary = try tab.group.editor.openDiff(key("bin.dat", .allChanges))
    pumpMain(until: { binary.content == .unavailable(.notText) }, "バイナリ表示不可")
    XCTAssertNil(binary.stageProgress, "バイナリでは nil")

    // 6. .overlap を含む 3 層（上段 1 ＋ 下段 1 ＋ 別未ステージ 1）→ 1/3
    var overlapLines = (0..<12).map { "line \($0)" }
    overlapLines[1] = "OVERLAP_INDEX"
    try repo.write("ov.txt", (0..<12).map { "line \($0)" }.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "ov.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "ov"]).isSuccess)
    try repo.write("ov.txt", overlapLines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "ov.txt"]).isSuccess)
    overlapLines[1] = "OVERLAP_WORK"
    overlapLines[9] = "UNSTAGED_9"
    try repo.write("ov.txt", overlapLines.joined(separator: "\n") + "\n")
    let overlap = try tab.group.editor.openDiff(key("ov.txt", .allChanges))
    pumpMain(
      until: { overlap.stageProgress == DiffStageProgress(staged: 1, total: 3) }, "overlap 進捗 1/3")

    // 7. 実行権限のみステージ＋本文編集（inStaged && inChanges だが HEAD==index で .twoWay）→ nil
    try repo.write("mode.sh", "m0\nm1\n")
    XCTAssertTrue(repo.git(["add", "mode.sh"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "mode"]).isSuccess)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: repo.url("mode.sh").path)
    XCTAssertTrue(repo.git(["add", "mode.sh"]).isSuccess)
    try repo.write("mode.sh", "m0\nM1\n")
    let modeOnly = try tab.group.editor.openDiff(key("mode.sh", .allChanges))
    pumpMain(until: { modeOnly.isCaughtUp }, "mode 混在準備")
    XCTAssertNil(modeOnly.stageProgress, "実行権限のみステージの .partial はテキスト片側 0 件のため nil")
  }

  /// サブモジュール区画（`Subproject commit` 仮想テキスト）は 2 層・3 層（並列含む）ともガター・行番号選択・進捗比を抑止する。
  func testSubmoduleDiffSuppressesStageGutterAndSelection() throws {
    try repo.addSubmodule("sub")
    try repo.write("sub/t.txt", "dirty\n")
    let (tab, _) = makeTab(width: 1280, height: 500)
    detachBody(tab)

    let diff = try tab.group.editor.openDiff(key("sub", .workingTree))
    pumpMain(until: { diff.isCaughtUp }, "サブモジュール準備")
    guard case .twoWay(let twoWayHunks, _)? = diff.applied?.plan else {
      return XCTFail("2 層サブモジュールは .twoWay")
    }
    XCTAssertFalse(twoWayHunks.isEmpty, "前提: サブモジュールに非空変更がある")
    XCTAssertTrue(diff.isSubmodule, "一次事実でサブモジュール判定")
    XCTAssertTrue(diff.gutterActions.isEmpty, "サブモジュールにはガターボタンを出さない")
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    XCTAssertFalse(surface.rows.hasNumberSelect, "サブモジュールには行番号選択を付けない")
    XCTAssertNil(diff.stageProgress)

    // 3 層（A → B → C）の並列でもサブモジュールは進捗比 nil・ガター／両面の行番号選択抑止
    XCTAssertTrue(repo.git(["-C", "sub", "add", "t.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["-C", "sub", "commit", "-qm", "b"]).isSuccess)
    XCTAssertTrue(repo.git(["add", "sub"]).isSuccess)
    try repo.write("sub/t.txt", "c\n")
    let layeredSub = try tab.group.editor.openDiff(key("sub", .allChanges))
    pumpMain(
      until: { layeredSub.isCaughtUp && layeredSub.oldSurface != nil }, "3 層サブモジュール並列")
    guard case .layered(let segments, _)? = layeredSub.applied?.plan else {
      return XCTFail("3 層サブモジュールは .layered")
    }
    XCTAssertTrue(
      segments.contains {
        if case .overlap = $0.kind { return true }
        return false
      }, "前提: A → B → C サブモジュールは .overlap を含む")
    XCTAssertTrue(layeredSub.isSubmodule)
    XCTAssertTrue(layeredSub.gutterActions.isEmpty)
    XCTAssertNil(layeredSub.stageProgress)
    let leftSubSurface = try XCTUnwrap(layeredSub.oldSurface as? MetalTextSurface)
    let rightSubSurface = try XCTUnwrap(layeredSub.newSurface as? MetalTextSurface)
    XCTAssertFalse(leftSubSurface.rows.hasNumberSelect, "3 層並列サブモジュール左面に行番号選択を付けない")
    XCTAssertFalse(rightSubSurface.rows.hasNumberSelect, "3 層並列サブモジュール右面に行番号選択を付けない")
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
      list.prepared[keys[0]]?.applied?.plan != nil && list.prepared[keys[1]]?.applied?.plan != nil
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
    pumpMain(until: {
      !list.stack.nearbySections.contains(AnyHashable(keys[1]))
        && list.prepared[keys[39]]?.applied?.plan != nil
    })
    XCTAssertTrue(list.wanted.contains(keys[1]), "選択中区画はスクロールアウトしても wanted に残る")
    XCTAssertNotNil(list.prepared[keys[1]], "選択中区画は破棄されない")

    // 画面外の選択保持区画 keys[1] から現在表示中の keys[39] へ直接排他切替すると keys[1] が即解放される
    let diff39 = try XCTUnwrap(list.prepared[keys[39]])
    let surf39 = try XCTUnwrap(diff39.newSurface)
    diff39.surface(
      surf39, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.staged.rawValue))
    XCTAssertEqual(list.lineSelection?.key, keys[39])
    XCTAssertFalse(list.wanted.contains(keys[1]), "排他切替で画面外の旧選択区画は wanted から外れる")
    XCTAssertNil(list.prepared[keys[1]], "排他切替直後に画面外の旧選択区画が prepared から解放される")

    // トグル全解除で空になる
    diff39.surface(
      surf39, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.staged.rawValue))
    XCTAssertNil(list.lineSelection)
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
    XCTAssertTrue(fixture.list.remake(fixture.keyA))
    XCTAssertNil(fixture.list.lineSelection, "remake で解除")
    pumpMain(until: { fixture.list.prepared[fixture.keyA]?.newSurface != nil })

    let remadeA = try XCTUnwrap(fixture.list.prepared[fixture.keyA])
    remadeA.surface(
      try XCTUnwrap(remadeA.newSurface),
      didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.staged.rawValue))
    XCTAssertNotNil(fixture.list.lineSelection)
    fixture.sourceA.setUnavailable(.notText)
    pumpMain(until: { fixture.list.lineSelection == nil }, ".unavailable 化で解除")

    fixture.sourceA.update(old: "o0\no1\n", new: "n0\nn1\n")
    pumpMain(until: { remadeA.content == .ready && remadeA.applied?.plan != nil })
    remadeA.surface(
      try XCTUnwrap(remadeA.newSurface),
      didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.staged.rawValue))
    XCTAssertNotNil(fixture.list.lineSelection)
    fixture.list.setFiles([fixture.keyB])
    XCTAssertNil(fixture.list.lineSelection, "setFiles からの脱落で解除")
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

  func makeTab(width: CGFloat = 900, height: CGFloat = 500) -> (WorkspaceTab, NSWindow) {
    let surfaces = EditorSurfaces(queriesRoot: nil, language: { .ja }, style: EditorStyle.make)
    let tab = WorkspaceTab.alone(cwd: repo.root, editorSurfaces: surfaces)
    let window = hostEditor(tab, width: width, height: height)
    tab.group.view.editor.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    addTeardownBlock { withExtendedLifetime(tab) {} }
    return (tab, window)
  }

  func detachBody(_ tab: WorkspaceTab) {
    tab.group.view.editor.scm.onChangesDidApply = { _, _ in }
  }

  func key(_ path: String, _ kind: EditorDiff.Kind) -> EditorDiff.Key {
    EditorDiff.Key(root: repo.root, path: path, kind: kind)
  }
}

@MainActor
final class FixedStageSource: EditorDiffSource {
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  var isCaughtUp: Bool { true }
  func resolve() -> EditorDiff.Resolution {
    .revisionsReplacing(EditorDiff.SideTexts(old: "a\nb\n", new: "A\nB\n"))
  }
}

@MainActor
final class MutableStageSource: EditorDiffSource {
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  var isCaughtUp: Bool { true }
  private var old: String?
  private var new: String?
  private var unavailable: EditorDiff.Unavailable?

  init(old: String?, new: String?) {
    self.old = old
    self.new = new
  }

  func update(old: String?, new: String?) {
    self.old = old
    self.new = new
    unavailable = nil
    onChange?(.material)
  }

  func setUnavailable(_ reason: EditorDiff.Unavailable) {
    unavailable = reason
    onChange?(.material)
  }

  func resolve() -> EditorDiff.Resolution {
    if let unavailable { return .unavailable(unavailable) }
    return .revisionsReplacing(EditorDiff.SideTexts(old: old, new: new))
  }
}
