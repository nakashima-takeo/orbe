import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// PR のコメントの編集と削除・1 行の札・提案の枠の flow（fixture は `PrFixtures` と、`PrFixtureReview` の自分のコメントと
/// 提案つきのコメントのスレッド）。面を付けた窓の中で dark と light を撮る（面の中の確認は、窓から外れるとキャンセルに
/// なる）。
/// - `editor_pr_comment_edits`: 自分の未送信のコメントのスレッドの開いた姿（1 行と範囲）と提案の枠（1 行と複数行）・自分の
///   送信済みのコメントの「編集」「削除」→ 未送信のコメントの「編集」のホバー →「編集」で編集の欄 → 欄で直す → レビューの
///   ポップアップの「編集中」の札 →「保存」で欄が消える →「折りたたむ」で 1 行の札 → 範囲の札を押して開く → 送信済みの
///   コメントの「削除」の確認 → 送信済みのコメントの編集の欄 → 保存の失敗 → 編集しているコメントが GitHub から消えた姿 →
///   未送信のコメントの「削除」。
extension DesignFlowSnapshotTests {
  func testEditorPrCommentEdits() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.review.showOwnComments()
    scene.warmUp(size: NSSize(width: 1100, height: 760))
    pumpMain(until: { scene.isReady }, "PR の中身と帯が揃う")
    let steps = CommentEditSteps(scene: scene)
    try renderInPlace(
      scene.pane, name: "editor_pr_comment_edits", dir: previewDir("flows"),
      appearances: [true, false],
      steps: [
        ("opened", steps.open),
        ("edit_hover", steps.hoverEdit),
        ("editing_pending", steps.editPending),
        ("typed", steps.typeInEditor),
        ("review_editing", steps.openReview),
        ("saved", steps.saveEdit),
        ("banners", steps.collapseOwn),
        ("expanded", steps.expandBanner),
        ("confirm", steps.deleteSubmitted),
        ("editing", steps.editSubmitted),
        ("save_failed", steps.failSave),
        ("comment_gone", steps.loseComment),
        ("pending_deleted", steps.deletePending),
      ])
  }
}

/// PR のコメントの編集と削除の flow の各ステップ。
@MainActor
private struct CommentEditSteps {
  let scene: PrFixtures.Scene

  private var diff: EditorDiff? { scene.pane.diff }
  private var surface: MetalTextSurface? { diff?.newSurface as? MetalTextSurface }

  private func settle() {
    let scene = scene
    pumpMain(until: { scene.isDiffReady }, "PR の diff が揃う")
    diff?.old?.waitUntilCaughtUp()
    diff?.newRevision?.waitUntilCaughtUp()
    for surface in scene.pane.diff.map(scene.pane.diffSurfaces) ?? [] {
      (surface as? MetalTextSurface)?.flush()
    }
  }

  private func zone(_ id: String) -> PrCommentZone? {
    diff?.comments?.zone(thread: id)
  }

  private func press(_ thread: String, _ control: PrCommentControl) {
    guard let zone = zone(thread) else { return XCTFail("前提: スレッド \(thread)") }
    zone.zone(.pressed(control))
    settle()
  }

  func open() {
    scene.openDiff()
    settle()
    surface?.scroll(toFirstLine: 7)
    settle()
  }

  func hoverEdit() {
    zone("T_own_line")?.zone(.entered(PrCommentControl.edit(comment: "C_10")))
    settle()
  }

  func editPending() {
    zone("T_own_line")?.zone(.exited(PrCommentControl.edit(comment: "C_10")))
    press("T_own_line", .edit(comment: "C_10"))
  }

  func typeInEditor() {
    guard let zone = zone("T_own_line"), let editor = zone.editors["C_10"]?.composer else {
      return XCTFail("前提: 編集の欄")
    }
    zone.surface?.replaceText(
      of: editor.field,
      with: "queue の優先度は .userInitiated にしませんか。\n描画の知らせなので、遅れると目に見えます。")
    settle()
  }

  /// 保存していない編集があるまま、レビューのポップアップを開く（未送信のコメントの行に「編集中」の札が出る）。
  func openReview() {
    let review = scene.pane.reviewPopup
    pumpMain(until: { review.canOpen }, "レビューのやりとりが届く")
    review.toggle()
    pumpMain(until: { review.isOpen }, "ポップアップが開く")
  }

  /// ポップアップを閉じて、編集の欄の「保存」を押す。
  func saveEdit() {
    let review = scene.pane.reviewPopup
    review.toggle()
    pumpMain(until: { !review.isOpen }, "ポップアップが閉じる")
    press("T_own_line", .save(comment: "C_10"))
  }

  /// 自分の未送信のコメントのスレッド 2 つを「折りたたむ」で畳む（1 行の札になる）。
  func collapseOwn() {
    press("T_own_line", .collapse)
    press("T_own_range", .collapse)
  }

  func expandBanner() {
    press("T_own_range", .expand)
  }

  /// 送信済みの自分のコメントの「削除」を押す（面の中の確認が出る）。
  func deleteSubmitted() {
    surface?.scroll(toFirstLine: 12)
    settle()
    press("T_suggest_range", .delete(comment: "C_13"))
  }

  /// 確認をキャンセルし、送信済みの自分のコメント（提案つき）の「編集」を押す。
  func editSubmitted() {
    scene.pane.confirm.close(.owner)
    press("T_suggest_range", .edit(comment: "C_13"))
  }

  /// 直して、失敗を返す出どころで「保存」を押す（編集の欄が残り、失敗の文が出る）。
  func failSave() {
    guard let zone = zone("T_suggest_range"), let editor = zone.editors["C_13"]?.composer else {
      return XCTFail("前提: 編集の欄")
    }
    zone.surface?.replaceText(of: editor.field, with: editor.text + "\n\nテストも足します。")
    scene.review.writes = .fail(.unreachable)
    press("T_suggest_range", .save(comment: "C_13"))
    revealBottom(of: zone)
  }

  /// 絵の差し込み `zone` の下端（失敗の文・置き場所の文）が見えるところまでスクロールする。
  private func revealBottom(of zone: PrCommentZone) {
    let bottom = zone.pictureHeight
    zone.surface?.reveal(zone, from: max(0, bottom - 320), to: bottom, policy: .minimal)
    settle()
  }

  /// 編集しているコメントを、GitHub の側で削除する（編集の欄が残り、保存できない姿になる）。
  func loseComment() {
    scene.review.writes = .succeed
    scene.review.write(.deleteComment("C_13")) { _ in }
    scene.panel.state?.reload()
    let zone = zone("T_suggest_range")
    pumpMain(
      until: {
        guard case .thread(let thread)? = zone?.subject else { return false }
        return thread.comments.map(\.id) == ["C_14"]
      }, "コメントが消えた読み直しが届く")
    settle()
    if let zone { revealBottom(of: zone) }
  }

  /// 未送信のコメントの「削除」を押す（確認なしに消える）。
  func deletePending() {
    surface?.scroll(toFirstLine: 7)
    press("T_own_range", .delete(comment: "C_11"))
    let layer = diff?.comments
    pumpMain(until: { layer?.zone(thread: "T_own_range") == nil }, "スレッドが消える")
    settle()
  }
}
