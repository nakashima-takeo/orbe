import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// PR のスレッドの返信欄の flow `editor_pr_reply`（面を付けた窓の中で dark と light。fixture は `PrFixtures` と
/// `PrFixtureReview`。未送信のレビューが無い所から始める）。既定のスレッド（行 12）の返信欄の、待機 → フォーカスが入った
/// 空の欄 → 入力中（未送信 0 件）→ 送信中（答えを止める）→ 通信の失敗 → 解決だけの失敗 → 競合（ほかの画面で未送信の
/// レビューが作られていた）→ 入力中（未送信 1 件以上）→ 並列で右の面の幅 420 の入力中（未送信 1 件以上・未送信 0 件）。
extension DesignFlowSnapshotTests {
  func testEditorPrReply() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.review.dropPendingReview()
    scene.warmUp(size: NSSize(width: 1100, height: 760))
    pumpMain(until: { scene.isReady }, "PR の中身と帯が揃う")
    let steps = ReplySteps(scene: scene)
    try renderInPlace(
      scene.pane, name: "editor_pr_reply", dir: previewDir("flows"), appearances: [true, false],
      steps: [
        ("idle", steps.open),
        ("focused", steps.focus),
        ("typing", { steps.type("FocusRestoreTests を追加して修正しました。") }),
        ("sending", steps.send),
        ("failed", steps.fail),
        ("resolve_failed", steps.failResolve),
        ("conflict", steps.conflict),
        ("typing_pending", steps.addToReview),
        ("narrow_pending", steps.narrow),
        ("narrow_publish", steps.dropPendingReview),
      ])
  }
}

/// 返信欄の flow の各ステップ。
@MainActor
private struct ReplySteps {
  let scene: PrFixtures.Scene

  private var diff: EditorDiff? { scene.pane.diff }
  private var thread: PrCommentZone? { diff?.comments?.zone(thread: "T_coalesce") }
  private var state: PullRequestState? { scene.panel.state }

  private func settle(_ step: String = #function) {
    let scene = scene
    pumpMain(until: { scene.isDiffReady }, "PR の diff が揃う（\(step)）")
    for surface in scene.pane.diff.map(scene.pane.diffSurfaces) ?? [] {
      (surface as? MetalTextSurface)?.flush()
    }
  }

  /// StateHooks.swift の diff を開き、既定のスレッドが見える所までスクロールする。
  func open() {
    scene.openDiff()
    settle()
    (diff?.newSurface as? MetalTextSurface)?.scroll(toFirstLine: 29)
    settle()
  }

  /// 既定のスレッドの返信欄にフォーカスだけを入れる（操作の段が開く。本文が空なので、案内は出ずボタンは押せない）。
  func focus() {
    guard let thread, let surface = thread.surface else { return XCTFail("前提: 既定のスレッド") }
    surface.focus(thread.composer.field)
    settle()
  }

  /// 既定のスレッドの返信欄にフォーカスを入れ、`text` を打つ。
  func type(_ text: String) {
    guard let thread, let surface = thread.surface else { return XCTFail("前提: 既定のスレッド") }
    surface.focus(thread.composer.field)
    surface.replaceText(of: thread.composer.field, with: text)
    settle()
  }

  /// 答えを返さない出どころで、主ボタン（「返信」）を押す。
  func send() {
    scene.review.writes = .hold
    thread?.zone(.pressed(PrCommentControl.reply(.published, resolve: false)))
    settle()
  }

  /// 止めた答えを失敗で返す（打った文が残り、赤い帯が出る）。
  func fail() {
    scene.review.writes = .fail(.unreachable)
    scene.review.release()
    let thread = thread
    pumpMain(until: { thread?.band != nil && thread?.isWriting == false }, "失敗が届く")
    settle()
  }

  /// 解決だけを失敗させる出どころで「返信して解決」を押す（返信は公開され、欄が空になり、赤い帯が出る）。
  func failResolve() {
    scene.review.writes = .succeed
    scene.review.resolveFailure = .unreachable
    thread?.zone(.pressed(PrCommentControl.reply(.published, resolve: true)))
    let thread = thread
    pumpMain(until: { thread?.band != nil && thread?.isWriting == false }, "解決だけの失敗が届く")
    scene.review.resolveFailure = nil
    settle()
  }

  /// ほかの画面で未送信のレビューが作られた後に、打った返信を「返信」で送る（黄の帯が出て、主ボタンが「レビューに追加」に
  /// 替わる）。
  func conflict() {
    type("修正済みです。")
    scene.review.createPendingReviewElsewhere()
    thread?.zone(.pressed(PrCommentControl.reply(.published, resolve: false)))
    let thread = thread
    pumpMain(
      until: { thread?.band == .conflict && thread?.route != .publish }, "競合が届き、届け先が替わる")
    settle()
  }

  /// 競合の後の返信を「レビューに追加」で積み、次の返信を打つ（案内に未送信のレビューの件数が出る）。
  func addToReview() {
    thread?.zone(.pressed(PrCommentControl.reply(.toPendingReview, resolve: false)))
    let thread = thread
    pumpMain(
      until: { thread?.composer.text.isEmpty == true && thread?.isWriting == false },
      "返信がレビューに積まれる")
    type("こちらも同じ方針に揃えます。")
  }

  /// 左の列を閉じて並列にし、右の面の幅を 420 にして、既定のスレッドの返信欄が見える所までスクロールする。
  func narrow() {
    let pane = scene.pane
    pane.sidebar.setOpen(false)
    pumpMain(until: { pane.diff.map { pane.diffSurfaces($0).count == 2 } ?? false }, "並列になる")
    pane.moveDiffDivider(toLeft: pane.belowHeaderRect.width - 420)
    settle()
    (diff?.newSurface as? MetalTextSurface)?.scroll(toFirstLine: 47)
    type("こちらも同じ方針に揃えます。")
  }

  /// 未送信のレビューを無くして読み直す（主ボタンが「返信」に戻る）。
  func dropPendingReview() {
    scene.review.dropPendingReview()
    state?.reload()
    let thread = thread
    pumpMain(until: { thread?.route == .publish }, "未送信のレビューが無いと分かる")
    type("FocusRestoreTests を追加して修正しました。")
  }
}
