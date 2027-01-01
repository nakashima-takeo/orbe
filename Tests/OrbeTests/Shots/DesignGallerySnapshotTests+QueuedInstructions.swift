import AppKit
import SwiftUI

@testable import Orbe

extension DesignGallerySnapshotTests {
  private static let queuedInstructions = [
    "テストが通ったら、変更を 1 つのコミットにまとめてください",
    "次に、ログイン画面の入力チェックを直してください。\nエラーの文も見直してください。",
    "README の手順を新しい設定に合わせて更新し、古い画像を差し替えて、リンク切れがないか確かめてください",
  ].map { QueuedInstruction(id: UUID(), text: $0) }

  func renderQueuedInstructionSnapshots(dir: URL) throws {
    let normal = StatusRowModel()
    normal.workspace = "orbe"
    normal.strip = TabStrip(
      titles: [
        "ログイン画面の修正", "swift test", "codex", "依存の更新", "設計の確認", "IME 変換の修正", "週次レポート", "夜間ビルド",
      ],
      glyphs: [.working, nil, .waiting, .done, nil, .working, .working, nil],
      tabIds: Array(1...8), segments: [0..<2, 2..<3, 3..<5, 5..<6, 6..<7, 7..<8],
      colorIndices: [37, 0, 40, 0, 0, 0], jobStart: 4,
      queuedInstructions: Dictionary(
        uniqueKeysWithValues: [0, 2, 3, 4, 6].map { ($0, Self.queuedInstructions) }))
    normal.selection = .tab(0)
    normal.location = [.dim("~/github/orbe")]
    try writeChromeBandPair(
      normal, size: NSSize(width: 1120, height: 130), name: "statusrow_queued", dir: dir)

    let floor = StatusRowModel()
    floor.workspace = "orbe"
    let glyphCycle: [AgentStateIcon.Kind?] = [.working, .waiting, .done, nil]
    floor.strip = TabStrip(
      titles: (0..<14).map { "terraform-apply-session-\($0)" },
      glyphs: (0..<14).map { glyphCycle[$0 % glyphCycle.count] },
      tabIds: Array(1...14), segments: [0..<4, 4..<7, 7..<8, 8..<12, 12..<13, 13..<14],
      colorIndices: [37, 40, 0, 31, 0, 0], jobStart: 3,
      queuedInstructions: Dictionary(
        uniqueKeysWithValues: stride(from: 0, to: 14, by: 2).map { ($0, Self.queuedInstructions) }))
    floor.selection = .tab(9)
    try writeChromeBandPair(
      floor, size: statusRowStageSize, name: "statusrow_queued_floor", dir: dir)

    try writePNG(
      VStack(alignment: .leading, spacing: Theme.Space.note) {
        StatusRowView(model: normal).tabMenu(normal.strip.cells[0])
      }
      .padding(Theme.Space.phrase)
      .frame(width: 480, height: 220, alignment: .topLeading)
      .background(Color.theme.bgBase),
      size: NSSize(width: 480, height: 220), name: "tab_menu_queued.png", dir: dir)
  }
}
