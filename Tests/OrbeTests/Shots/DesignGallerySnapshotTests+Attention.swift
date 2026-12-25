import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {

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
        let row = AttentionRow(
          tabId: 9101 + index, workspaceName: pair.0, tabTitle: "emit API 移行",
          state: "waiting", message: pair.1, stateChangedAt: Date())
        store.apply(rows: [row])
        store.noteTransient(row, dwell: 7)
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

  func renderAttentionSnapshots(dir: URL) throws {
    let stage = NSSize(width: 640, height: 520)

    let palette = AttentionPaletteModel(localization: LocalizationStore(language: .ja))
    palette.setRows(attentionFixtureRows())
    palette.render.selected = 0
    try writePNG(
      paletteOverlaySnapshot(palette.render, canvas: stage),
      size: stage, name: "attention_palette.png", dir: dir)

    let empty = AttentionPaletteModel(localization: LocalizationStore(language: .ja))
    try writePNG(
      paletteOverlaySnapshot(empty.render, canvas: stage),
      size: stage, name: "attention_palette_empty.png", dir: dir)

    let rows = attentionFixtureRows()
    try writePNG(
      menuBarStrip(rows: rows), size: NSSize(width: 420, height: 320),
      name: "menubar_states.png", dir: dir)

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
