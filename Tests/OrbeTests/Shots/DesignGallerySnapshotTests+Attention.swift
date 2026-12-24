import OrbeJobCore
import SwiftUI
import XCTest

@testable import Orbe

/// Attention（パレットとメニューバー投影）のギャラリー。
extension DesignGallerySnapshotTests {

  /// Attention の代表 6 行（working 2 / waiting 2 / done 2・新しい順）。
  private func attentionFixtureRows() -> [AttentionRow] {
    let now = Date()
    return [
      AttentionRow(
        tabId: 9006, workspaceName: "api-gateway", tabTitle: "deploy スクリプト整理",
        state: "waiting",
        message: "ビルド成果物の掃除方法を選んでください。1) rm -rf dist で全削除して作り直す 2) dist/legacy だけ残して選択削除 "
          + "3) 何もしない。CI キャッシュは 1) の場合のみ無効化が必要です。どれで進めますか？",
        stateChangedAt: now.addingTimeInterval(-45)),
      AttentionRow(
        tabId: 9005, workspaceName: "ghostty-fork", tabTitle: "renderer テスト追加",
        state: "working", message: nil, stateChangedAt: now.addingTimeInterval(-60)),
      AttentionRow(
        tabId: 9004, workspaceName: "orbe-core", tabTitle: "docs 同期", state: "done",
        message: "PR #142 を作成しました +18 −4。emit API の説明を README と docs/emit.md の両方に反映済み。",
        stateChangedAt: now.addingTimeInterval(-2 * 60)),
      AttentionRow(
        tabId: 9003, workspaceName: "orbe-core", tabTitle: "emit API 移行", state: "waiting",
        message: "Bash の許可が必要です — bin/rails db:migrate（スキーマに 2 テーブル追加）",
        stateChangedAt: now.addingTimeInterval(-3 * 60)),
      AttentionRow(
        tabId: 9002, workspaceName: "orbe-core", tabTitle: "emit API 移行", state: "working",
        message: nil, stateChangedAt: now.addingTimeInterval(-4 * 60)),
      AttentionRow(
        tabId: 9001, workspaceName: "orbe-remote-ios", tabTitle: "CI 修復", state: "done",
        message: "build OK — 変更なし", stateChangedAt: now.addingTimeInterval(-8 * 60)),
    ]
  }

  /// メニューバーアイテムの 4 態（①静か ②滲み出し ③収縮 ④ドロップダウン中）を縦に並べる。
  /// ②の幅配分は WS 名と本文の長短で決まる（WS 名は上限 120 までハグ・本文は残り予算まで
  /// ハグ）ため、両軸の 2×2 を並べ、上限での切り詰めと短い内容での縮みを静止確認できるようにする。
  /// `.fixedSize()` で実メニューバーと同じ ideal サイズ（intrinsicContentSize）で撮る。
  private func menuBarStrip(rows: [AttentionRow]) -> some View {
    let shortWS = "orbe-core"
    let longWS = "very-long-workspace-name-here-xxx"
    let longMessage = "Bash の許可が必要です — bin/rails db:migrate（スキーマに 2 テーブル追加）"
    let shortMessage = "完了"
    let transientStores =
      [
        (shortWS, longMessage), (longWS, longMessage),
        (shortWS, shortMessage), (longWS, shortMessage),
      ]
      .enumerated()
      .map { index, pair -> AttentionStore in
        let store = AttentionStore()
        // ②が指す行は一覧にも居る（居なければ `apply(rows:)` が②を取り下げる）＝件数は 1 以上。
        let row = AttentionRow(
          tabId: 9101 + index, workspaceName: pair.0, tabTitle: "emit API 移行",
          state: "waiting", message: pair.1, stateChangedAt: Date())
        store.apply(rows: [row])
        store.noteTransient(.tab(row), dwell: 7)  // 撮るのは②の姿——滞留は画に出ない
        return store
      }
    let countStore = AttentionStore()
    countStore.apply(rows: rows)
    let openUI = MenuBarUIState()
    openUI.dropdownOpen = true
    return VStack(alignment: .trailing, spacing: Theme.Space.beat) {
      MenuBarStatusView(store: AttentionStore(), ui: MenuBarUIState(), phase: .closed).fixedSize()
      ForEach(Array(transientStores.enumerated()), id: \.offset) { _, store in
        MenuBarStatusView(store: store, ui: MenuBarUIState(), phase: .open).fixedSize()
      }
      MenuBarStatusView(store: countStore, ui: MenuBarUIState(), phase: .closed).fixedSize()
      MenuBarStatusView(store: countStore, ui: openUI, phase: .closed).fixedSize()
    }
    .padding(Theme.Space.bar)
    .background(Color.theme.bgBase)
  }

  /// ジョブの知らせ（確認待ち・失敗・完了・きっかけの問題）と、長いジョブ名と、出し直した知らせ。最後の 1 本は、見比べるための
  /// エージェントの知らせ。
  private func menuBarJobStrip(_ language: Language) -> some View {
    let localization = LocalizationStore(language: language)
    let run = UUID()
    let wait = ConversationWait(conversation: UUID(), since: TimerClock.uptime.now())
    func job(
      _ name: String, _ event: JobNotice.Event, _ status: L10nKey, others: Int? = nil
    ) -> AttentionStore.TransientContent {
      .job(
        JobNotice(job: JobKey(workspace: UUID(), id: "job"), name: name, event: event),
        status: localization.string(status),
        others: others.map { localization.format(.menubarJobOthers, $0) })
    }
    let agent = AttentionRow(
      tabId: 9301, workspaceName: "orbe-core", tabTitle: "emit API 移行", state: "waiting",
      message: "Bash の許可が必要です", stateChangedAt: Date())
    let contents = [
      job("nightly-review", .waitingInput(run: run, wait), .menubarJobWaiting),
      job("nightly-review", .failed(run: run), .menubarJobFailed),
      job("nightly-review", .succeeded(run: run), .menubarJobDone),
      job(
        "リリースノートの下書きと依存パッケージの更新確認と公開前の点検をまとめて行うジョブ",
        .waitingInput(run: run, wait), .menubarJobWaiting),
      job("nightly-review", .failed(run: run), .menubarJobFailed, others: 2),
      job(
        "リリースノートの下書きと依存パッケージの更新確認と公開前の点検をまとめて行うジョブ", .failed(run: run),
        .menubarJobFailed, others: 143),
      job("nightly-review", .triggerProblem(.stopped, trigger: "t"), .menubarJobStopped),
      job("nightly-review", .triggerProblem(.check, trigger: "t"), .menubarJobCheckFailed),
      job(
        "リリースノートの下書きと依存パッケージの更新確認と公開前の点検をまとめて行うジョブ",
        .triggerProblem(.condition(reason: ""), trigger: "t"), .menubarJobConditionError,
        others: 143),
      .tab(agent),
    ]
    let stores = contents.map { content -> AttentionStore in
      let store = AttentionStore()
      store.noteTransient(content, dwell: 7)
      return store
    }
    return VStack(alignment: .trailing, spacing: Theme.Space.beat) {
      ForEach(Array(stores.enumerated()), id: \.offset) { _, store in
        MenuBarStatusView(store: store, ui: MenuBarUIState(), phase: .open).fixedSize()
      }
    }
    .padding(Theme.Space.bar)
    .background(Color.theme.bgBase)
  }

  func renderAttentionSnapshots(dir: URL) throws {
    let stage = NSSize(width: 640, height: 520)

    // パレット（代表 6 行・overlay ごと）。
    let palette = AttentionPaletteModel(localization: LocalizationStore(language: .ja))
    palette.setRows(attentionFixtureRows())
    palette.render.selected = 0
    try writePNG(
      paletteOverlaySnapshot(palette.render, canvas: stage),
      size: stage, name: "attention_palette.png", dir: dir)

    // 空状態（情報行 1 本）。
    let empty = AttentionPaletteModel(localization: LocalizationStore(language: .ja))
    try writePNG(
      paletteOverlaySnapshot(empty.render, canvas: stage),
      size: stage, name: "attention_palette_empty.png", dir: dir)

    let rows = attentionFixtureRows()
    try writePNG(
      menuBarStrip(rows: rows), size: NSSize(width: 420, height: 320),
      name: "menubar_states.png", dir: dir)
    for language in [Language.ja, .en] {
      try writePNG(
        menuBarJobStrip(language), size: NSSize(width: 420, height: 400),
        name: "menubar_jobs_\(language.rawValue).png", dir: dir)
    }

    // ドロップダウン（④・幅 420・working 集約・フッター・権限ヒントなし/あり）。
    let store = AttentionStore()
    store.apply(rows: rows)
    for (name, granted) in [("menubar_dropdown.png", true), ("menubar_dropdown_hint.png", false)] {
      try writePNG(
        MenuBarDropdownView(
          store: store, localization: LocalizationStore(language: .ja),
          permissionGranted: granted,
          onSelectRow: { _ in }, onOpenOrbe: {}, onPermissionHint: {}
        )
        .padding(Theme.Space.phrase)
        .background(Color.theme.bgSunken),
        size: NSSize(width: 470, height: 520), name: name, dir: dir)
    }
  }
}
