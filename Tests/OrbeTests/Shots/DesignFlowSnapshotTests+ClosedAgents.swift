import SwiftUI
import XCTest

@testable import Orbe

private enum ClosedAgentsFixture {
  static let root = "/repo/main"
  static let home = NSHomeDirectory()

  static func item(
    _ title: String?, cli: String = "agy", folder: String? = nil, ago: TimeInterval,
    sent: [(String, String)] = [], count: Int? = nil, titleAtClose: String? = nil,
    harness: Bool = false
  ) -> ClosedAgentItem {
    let kind: ClosedAgentItem.Kind =
      harness
      ? .harness(conversationId: UUID(), rootKind: HarnessAgentKind(rawValue: cli) ?? .claude)
      : .terminal(sessionId: UUID().uuidString, command: cli)
    return ClosedAgentItem(
      kind: kind, cwd: folder ?? root, title: title,
      sentMessages: messages(sent, count: count ?? sent.count), titleAtClose: titleAtClose,
      isAtWorkspaceRoot: folder == nil, closedAt: Date().addingTimeInterval(-ago - 1))
  }

  private static func messages(_ sent: [(String, String)], count: Int) -> SentMessages? {
    var all = sent.compactMap { SentMessages.Message($0.1, sentAt: date($0.0)) }
    guard let first = all.first else { return nil }
    let filler = (all.count..<max(count, all.count)).compactMap { _ in
      SentMessages.Message("続けて", sentAt: first.sentAt)
    }
    all.insert(contentsOf: filler, at: 1)
    return SentMessages(all)
  }

  private static func date(_ label: String) -> Date {
    let parts = label.split { !$0.isNumber }.compactMap { Int($0) }
    let components = DateComponents(
      year: 2026, month: parts[0], day: parts[1], hour: parts[2], minute: parts[3])
    return Calendar.current.date(from: components) ?? .distantPast
  }

  static let hour: TimeInterval = 3600
  static let day: TimeInterval = 86400

  static let list: [ClosedAgentItem] = [
    item(
      "Tidy up the help screens", ago: hour,
      sent: [("12/03 10:12", "見出しのlabelに迷う？各panelの余白がそろっていない箇所を見つけた。labelも合わせて全部そろえてください。")],
      count: 84),
    item(
      "Compare two-column layout suggestions", ago: hour,
      sent: [("12/04 13:20", "> なら、配置変更案でどれを選べば一覧が読みやすくなるのかが分かる？")], count: 26),
    item(
      "Consolidate panel-divider color definitions", ago: hour,
      sent: [
        (
          "12/05 09:41",
          "/task:simplify panel-dividerのような仕掛けを入れたはずだけど、"
            + "それが連動せず狭い画面にしたときに線が途中で消えているように見えて気になっている。直し方の案を出してください。"
        ),
        ("12/07 17:28", "この罫線は残してもいい？"),
      ], count: 31),
    item(
      "Run v2b1-table-renderer Stage 4 baseline", ago: day,
      sent: [("12/06 11:06", "このスクリーンでの次の確認は？")], count: 4),
    item(
      "Wide card draw margin check", ago: day,
      sent: [("12/06 10:18", "横のカードの余白は全部直せたかな？")]),
    item(
      "npm link の設定ファイルエラー", cli: "claude", ago: 2 * day,
      sent: [("12/05 14:50", "[Pasted text #2 +14 lines] 直せる？")], count: 5),
    item(
      "折れ線グラフの目盛表示による比較", ago: 19 * day,
      sent: [("11/09 16:04", "このレイアウトのCの部品とは別に、目盛の細かなすき間まで測れるようにしたいです。")], count: 57),
  ]

  static let inOtherFolder: [ClosedAgentItem] = [
    item(
      "Restyle demo-viewer table scroll UI", folder: home + "/sample/demo-viewer", ago: hour,
      sent: [
        ("12/05 15:36", "並べてから選ぶ。まだ決めない。"),
        ("12/07 18:05", "どこから直すと早いの？上から順番の案で。何が足りていないのですか？"),
      ], count: 9),
    item(
      "demo-viewerの横スクロール", cli: "claude", folder: home + "/sample/demo-viewer", ago: hour,
      sent: [("12/07 18:22", "demo-viewerだと、横スクロール時の表示が重いのでもっと軽くする手はありますか。")]),
    item(
      "Restyle demo-viewer scroll table header", folder: home + "/sample/demo-viewer",
      ago: 2 * day, sent: [("12/05 08:14", "try"), ("12/05 08:15", "作り直して")]),
  ]

  private static let long = String(repeating: "一覧の行と右の詳細の幅を見直して、長い文でも読めるようにしてください。", count: 9)

  static let variants: [ClosedAgentItem] = [
    item(
      "長い文が 2 つ", ago: 90,
      sent: [("11/21 09:10", long), ("11/22 18:40", long + "最後に、配色も確かめてください。")], count: 4),
    item(nil, cli: "codex", ago: 8 * 60, sent: [("11/22 10:00", "会話名が無い会話は、最初に送った文が見出しになる")]),
    item(
      nil, cli: "claude", folder: "/repo/main/Sources", ago: 30 * 60, titleAtClose: "~/r/m/Sources"),
    item(
      "途中の文だけに一致", ago: 2 * hour,
      sent: [
        ("11/20 09:00", "一覧の並びを確かめてください"),
        ("11/20 09:30", "先に配置を決めてから、余白と字の大きさ、最後に吹き出しの色合いを薄紫でそろえてください"),
        ("11/20 10:00", "ありがとう"),
      ]),
    item(
      nil, cli: "claude", ago: 3 * hour, sent: [("11/22 11:20", "ハーネスの会話も CLI 名だけを出す")],
      harness: true),
  ]

  static let matchesBesideFolders: [ClosedAgentItem] = [
    "docs", "sidebar-resize-handle-v2", "closed-agents-list-with-a-very-long-worktree-name",
  ].map { name in
    item(
      "途中の文だけに一致", cli: "claude", folder: home + "/sample/" + name, ago: hour,
      sent: [
        ("11/20 09:00", "一覧の並びを確かめてください"),
        ("11/20 09:30", "先に配置を決めてから、余白と字の大きさ、最後に吹き出しの色合いを薄紫でそろえてください"),
        ("11/20 10:00", "ありがとう"),
      ])
  }
}

extension DesignFlowSnapshotTests {
  func testClosedAgents() throws {
    let palette = ClosedAgentsPaletteModel(localization: LocalizationStore(language: .ja))
    let card = NSSize(width: PaletteOverlay.sidePaneCardWidth, height: 446)
    let margin: CGFloat = 48
    try flow(
      "closed_agents",
      size: NSSize(width: card.width + margin * 2, height: card.height + margin * 2),
      render: {
        PaletteCard(model: palette.render, maxHeight: card.height)
          .frame(width: card.width, height: card.height)
          .padding(margin)
          .background {
            Color.theme.bgBase.overlay(Color(nsColor: Theme.Color.scrim))
          }
      },
      appearances: [true, false],
      steps: closedAgentsSteps(palette))

    let canvas = NSSize(width: PaletteOverlay.sidePaneCardWidth + margin * 2, height: 440)
    var window = canvas
    try flow(
      "closed_agents_low_window", size: canvas,
      render: {
        paletteOverlaySnapshot(palette.render, canvas: window)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .background(Color.theme.bgBase)
      },
      appearances: [true, false],
      steps: [
        ("long", { palette.setItems(ClosedAgentsFixture.variants) }),
        ("two_messages", { palette.setItems(ClosedAgentsFixture.list) }),
        ("shrink", { window = NSSize(width: 560, height: 360) }),
        ("heading_only", { window = NSSize(width: 560, height: 300) }),
        ("smallest", { window = NSSize(width: 144, height: 88) }),
        (
          "match_beside_folder",
          {
            window = NSSize(width: 560, height: 360)
            palette.setItems(ClosedAgentsFixture.matchesBesideFolders)
            palette.render.query = "薄紫"
            palette.render.onQueryChange()
          }
        ),
      ])
  }

  private func closedAgentsSteps(
    _ palette: ClosedAgentsPaletteModel
  ) -> [(label: String, action: () -> Void)] {
    func search(_ query: String) {
      palette.render.query = query
      palette.render.onQueryChange()
    }
    func show(_ items: [ClosedAgentItem], selected: Int) {
      search("")
      palette.setItems(items)
      palette.render.selected = selected
    }
    return [
      ("list", { show(ClosedAgentsFixture.list, selected: 2) }),
      (
        "search",
        {
          show(ClosedAgentsFixture.list + ClosedAgentsFixture.inOtherFolder, selected: 0)
          search("demo")
        }
      ),
      ("long", { show(ClosedAgentsFixture.variants, selected: 0) }),
      ("untitled", { palette.render.onDown() }),
      ("unsent", { palette.render.onDown() }),
      ("harness", { palette.render.onJumpBottom() }),
      ("match_in_middle", { search("薄紫") }),
      ("match_at_end", { search("配色") }),
      ("beside_folder", { show(ClosedAgentsFixture.matchesBesideFolders, selected: 0) }),
      ("match_beside_folder", { search("薄紫") }),
      ("no_match", { search("該当なし") }),
      ("empty", { show([], selected: 0) }),
      ("loading", { palette.setItems(nil) }),
    ]
  }
}
