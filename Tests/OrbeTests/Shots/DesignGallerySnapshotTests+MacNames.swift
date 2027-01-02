import SwiftUI
import XCTest

@testable import Orbe

private let mac = "Mac mini"
private let longMac = "MacBook Pro (14-inch, Nov 2024) in the meeting room (2)"

extension DesignGallerySnapshotTests {

  func renderMacNameSnapshots(dir: URL) throws {
    try renderMacChromeSnapshots(dir: dir)
    try renderMacAttentionSnapshots(dir: dir)
    try renderMacWorkspaceSnapshots(dir: dir)
  }

  private func renderMacChromeSnapshots(dir: URL) throws {
    func model(
      _ mac: String, workspace: String = "api-gateway", location: String = "~/work/api-gw",
      rollup: [(state: String, count: Int)]
    ) -> StatusRowModel {
      let model = StatusRowModel()
      model.workspace = workspace
      model.mac = mac
      model.strip = TabStrip(
        titles: ["検索の改善", "レビュー対応", "zsh"], glyphs: [.working, .waiting, nil])
      model.selection = .tab(0)
      model.location = [.dim(location)]
      model.rollup = rollup
      return model
    }
    let many = [("working", 3), ("waiting", 1), ("done", 5), ("idle", 2)]
    let few = [("working", 2), ("done", 1)]
    let size = NSSize(width: 760, height: 80)
    try writeChromeBandPair(
      model(mac, rollup: many), size: size, name: "statusrow_mac", dir: dir)
    try writeChromeBandPair(
      model(mac, rollup: few), size: size, name: "statusrow_mac_few", dir: dir)
    try writeChromeBandPair(
      model(longMac, rollup: many), size: size, name: "statusrow_mac_long", dir: dir)
    let narrow = NSSize(width: 520, height: 80)
    try writeChromeBandPair(
      model(mac, location: "~/work/api-gateway/services/search/index", rollup: many),
      size: narrow, name: "statusrow_mac_narrow", dir: dir)
    try writeChromeBandPair(
      model(longMac, workspace: "very-long-workspace-name-here", rollup: many),
      size: narrow, name: "statusrow_mac_narrow_long", dir: dir)
  }

  private func macAttentionRows() -> [AttentionRow] {
    let now = Date()
    return [
      AttentionRow(
        source: .tab(1), workspaceName: "api-gateway", mac: mac, title: "検索の改善",
        state: "waiting", message: "索引の作り直しを始めてよいですか？", stateChangedAt: now.addingTimeInterval(-125)
      ),
      AttentionRow(
        source: .tab(2), workspaceName: "orbe-core", title: "docs 同期",
        state: "done", message: "PR #142 を作成しました", stateChangedAt: now.addingTimeInterval(-190)),
      AttentionRow(
        source: .tab(3), workspaceName: "api-docs", mac: mac, title: "用語の統一",
        state: "done", message: "用語集に合わせて 12 か所を直しました",
        stateChangedAt: now.addingTimeInterval(-3 * 3600)),
      AttentionRow(
        source: .tab(4), workspaceName: "api-gateway", mac: mac,
        title: "検索の結果に出す候補の並べ替えと、除外の条件の見直しと、索引の作り直し",
        state: "waiting", message: "並べ替えの基準を選んでください",
        stateChangedAt: now.addingTimeInterval(-12 * 60), inquiryCount: 2),
      AttentionRow(
        source: .tab(5), workspaceName: "api-gateway", mac: longMac,
        title: "検索の結果に出す候補の並べ替えと、除外の条件の見直し",
        state: "done", message: nil, stateChangedAt: now.addingTimeInterval(-47 * 60)),
      AttentionRow(
        source: .tab(6), workspaceName: "orbe-core", title: "emit API 移行",
        state: "working", message: nil, stateChangedAt: now.addingTimeInterval(-30)),
      AttentionRow(
        source: .tab(7), workspaceName: "api-gateway", title: "テスト",
        state: "working", message: nil, stateChangedAt: now.addingTimeInterval(-40)),
      AttentionRow(
        source: .tab(8), workspaceName: "api-gateway", mac: mac, title: "テスト",
        state: "working", message: nil, stateChangedAt: now.addingTimeInterval(-50)),
    ]
  }

  private func renderMacAttentionSnapshots(dir: URL) throws {
    let localization = LocalizationStore(language: .ja)
    let rows = macAttentionRows()
    let palette = AttentionPaletteModel(localization: localization)
    palette.setRows(rows)
    for (name, width) in [("attention_mac", 640), ("attention_mac_narrow", 400)] {
      let stage = NSSize(width: width, height: 520)
      try writePNG(
        paletteOverlaySnapshot(palette.render, canvas: stage), size: stage, name: "\(name).png",
        dir: dir)
    }

    let store = AttentionStore()
    store.apply(rows: rows)
    try writePNG(
      MenuBarDropdownView(
        store: store, localization: localization, permissionGranted: true,
        onSelectRow: { _ in }, onOpenOrbe: {}, onPermissionHint: {}, onQuitAll: {}
      )
      .padding(Theme.Space.phrase)
      .background(Color.theme.bgSunken),
      size: NSSize(width: 470, height: 460), name: "menubar_mac_dropdown.png", dir: dir)

    let short = "索引を作り直しますか？"
    let long = "Bash の許可が必要です — bin/rails db:migrate（スキーマに 2 テーブル追加）"
    let transients = [
      ("api-gateway", mac, "完了"), ("api-gateway", mac, short), ("api-gateway", mac, long),
      ("very-long-workspace-name-here-xxx", longMac, long),
    ]
    .map { workspace, mac, message -> AttentionStore in
      let store = AttentionStore()
      store.noteTransient(
        .tab(
          AttentionRow(
            source: .tab(1), workspaceName: workspace, mac: mac, title: "検索の改善",
            state: "waiting", message: message, stateChangedAt: Date())), dwell: 7)
      return store
    }
    try writePNG(
      VStack(alignment: .trailing, spacing: Theme.Space.beat) {
        ForEach(Array(transients.enumerated()), id: \.offset) { _, store in
          MenuBarStatusView(store: store, ui: MenuBarUIState(), phase: .open).fixedSize()
        }
      }
      .padding(Theme.Space.bar)
      .background(Color.theme.bgBase),
      size: NSSize(width: 420, height: 180), name: "menubar_mac_transient.png", dir: dir)
  }

  private func renderMacWorkspaceSnapshots(dir: URL) throws {
    func item(
      _ name: String, mac: String? = nil, _ rollup: [(state: String, count: Int)], _ dir: String
    ) -> WorkspacePaletteModel.Item {
      WorkspacePaletteModel.Item(
        id: UUID(), name: name, isActive: false, dir: dir, canSetDir: true, canClose: true,
        mac: mac, live: .init(rollup: rollup, dormant: false))
    }
    let model = WorkspacePaletteModel(localization: LocalizationStore(language: .ja))
    model.setItems([
      item("api-client", [("idle", 1)], "/dev/api-client"),
      item("api-gateway", mac: mac, [("working", 2), ("waiting", 1)], "/work/api-gw"),
      item("api-docs", mac: mac, [("done", 2)], "/work/api-docs"),
      item(
        "api-search", mac: longMac, [("working", 2), ("waiting", 1), ("done", 3)],
        "/work/services/search/indexing/api-search"),
    ])
    for (name, width) in [("palette_mac_workspace", 640), ("palette_mac_workspace_narrow", 400)] {
      let stage = NSSize(width: width, height: 360)
      try writePNG(
        paletteOverlaySnapshot(model.render, canvas: stage), size: stage, name: "\(name).png",
        dir: dir)
    }

    let notifications = AnyView(
      HStack(spacing: Theme.Space.note) {
        Text("通知 オン")
        Text("⌘D").font(Font.theme.meta)
      }
      .font(Font.theme.codeCompact)
      .foregroundStyle(Color.theme.onAccent)
      .padding(.horizontal, 11)
      .frame(height: 24)
      .background(RoundedRectangle(cornerRadius: 6).fill(Color.theme.accentPrimary)))
    for (name, macs, width) in [
      ("palette_mac_segments", [mac, mac], 640),
      ("palette_mac_segments_narrow", [mac, longMac], 400),
    ] {
      let segments = ["この Mac"] + macs
      model.render.segments = segments.enumerated().map { index, label in
        PaletteModel.Segment(id: index, label: label, active: index == 2)
      }
      model.render.segmentLayout = .leading(trailing: notifications)
      let stage = NSSize(width: width, height: 360)
      try writePNG(
        paletteOverlaySnapshot(model.render, canvas: stage), size: stage, name: "\(name).png",
        dir: dir)
    }
  }
}
