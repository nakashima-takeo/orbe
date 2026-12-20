import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 実 `HarnessSessionsPopoverCard` / `HarnessSessionPaletteRowView` の描画・レイアウト契約
/// （短縮名・重複時のみ ID 併記・短縮モデル名／未設定時 CLI フォールバック・待ち件数表示位置・
/// 深さ 0〜4 等間隔インデント・幅 288pt 深さ 4 での短い役割名保護と現在閲覧中チェック印占有）を守る。
extension HarnessPalettesTests {
  private struct SessionTextNode {
    let text: String
    let frame: NSRect
  }

  /// 幅 288pt のセッション一覧カードは、短縮名・重複時のみ ID 併記・短縮モデル名（未設定時は CLI 名）・
  /// 未回答待ち件数（非 0 時のみモデル名直前）を描画し、状態語や閲覧中タグを出さない。
  func testSessionsPopoverCardShowsShortNamesDisambiguationWaitingAndUnsetCli() throws {
    enableSwiftUIAccessibility()
    let sessions = [
      viewSummary(
        "s1", seq: 1, parent: nil, kind: .claude, model: "claude-opus-4-7", state: .working),
      viewSummary(
        "s2", seq: 2, parent: "s1", role: "reviewer", kind: .codex, model: "codex-gpt-5.4",
        state: .idle, connected: false),
      viewSummary(
        "s3", seq: 3, parent: "s1", role: "reviewer", kind: .agy, model: nil,
        state: .done, connected: false),
      viewSummary(
        "s4", seq: 4, parent: "s1", role: "plan", kind: .claude, model: "claude-sonnet-4-6",
        state: .working),
      viewSummary(
        "s5", seq: 5, parent: "s1", role: nil, kind: .agy, model: nil,
        state: .idle, connected: false),
    ]
    let inquiries = ["q1", "q2"].map { id in
      HarnessInquiry(
        id: id, sessionId: "s2",
        kind: .question(questions: [
          HarnessUserQuestion(question: id, header: "h", options: [], multiSelect: false)
        ]))
    }

    let nodes = try renderSessionsCard(
      sessions: sessions, inquiries: inquiries, activeSessionId: "s4",
      width: Theme.Layout.harnessPopoverSessionsWidth)
    let texts = nodes.map(\.text)

    XCTAssertTrue(texts.contains("メイン"))
    XCTAssertEqual(texts.filter { $0 == "reviewer" }.count, 2)
    XCTAssertTrue(texts.contains("s2"), "重複役割の 1 件目に識別用 ID を添える")
    XCTAssertTrue(texts.contains("s3"), "重複役割の 2 件目に識別用 ID を添える")
    XCTAssertTrue(texts.contains("plan"))
    XCTAssertTrue(texts.contains("s5"), "役割なし子は ID を主表示名にする")
    XCTAssertFalse(texts.contains("s1"), "親行に ID を併記しない")
    XCTAssertFalse(texts.contains("s4"), "単独役割の子に ID を併記しない")

    XCTAssertTrue(texts.contains("opus-4-7"), "右端は <CLI>- 接頭辞を除いた短縮モデル名にする")
    XCTAssertTrue(texts.contains("gpt-5.4"))
    XCTAssertTrue(texts.contains("sonnet-4-6"))
    XCTAssertEqual(texts.filter { $0 == "agy" }.count, 2, "モデル未設定時は CLI 名へフォールバックする")
    XCTAssertFalse(texts.contains { $0.contains("(") }, "セッション一覧右端に (<CLI>) を併記しない")

    for forbidden in ["稼働", "休止", "閲覧中"] {
      XCTAssertFalse(texts.contains(forbidden), "セッション一覧に '\(forbidden)' を出さない: \(texts)")
    }

    let waitingText = L10n.format(.harnessSessionWaitingBadge, .ja, 2)
    let waitingNode = try XCTUnwrap(nodes.first { $0.text == waitingText }, "未回答待ち件数を表示する")
    XCTAssertEqual(
      nodes.filter { $0.text.hasPrefix("待ち ") }.count, 1, "待ち件数 0 の行には待ち表示を出さない")
    let s2Model = try XCTUnwrap(nodes.first { $0.text == "gpt-5.4" })
    XCTAssertLessThan(
      waitingNode.frame.maxX, s2Model.frame.minX, "待ち件数は右端短縮モデル名の左隣へ配置する")
  }

  /// 深さ 0〜4 の主表示名は段あたり 12pt ずつ等間隔にインデントされ、幅 288pt・深さ 4・重複 ID・
  /// 現在チェック印付きの行でも短い役割名と重複 ID を縮めず長いモデル名側を省略して枠内へ収め、
  /// 現在閲覧中行にのみチェック印分の幅が確保されることを守る。
  func testSessionsPopoverCardEqualDepthIndent288ptBalanceAndCurrentCheck() throws {
    enableSwiftUIAccessibility()
    let longModel = "sonnet-4-6-extended-preview"
    let roleName = "implementer"
    let sessions = [
      viewSummary("s1", seq: 1, parent: nil, kind: .claude, model: "claude-opus-4-7"),
      viewSummary("s2", seq: 2, parent: "s1", role: "d1", kind: .claude, model: "claude-opus-4-7"),
      viewSummary("s3", seq: 3, parent: "s2", role: "d2", kind: .claude, model: "claude-opus-4-7"),
      viewSummary("s4", seq: 4, parent: "s3", role: "d3", kind: .claude, model: "claude-opus-4-7"),
      viewSummary(
        "s5", seq: 5, parent: "s4", role: roleName, kind: .claude, model: "claude-\(longModel)"),
      viewSummary("s6", seq: 6, parent: "s1", role: roleName, kind: .codex, model: "gpt-5.4"),
    ]
    let popoverWidth = Theme.Layout.harnessPopoverSessionsWidth

    let wide = try renderSessionsCard(
      sessions: sessions, inquiries: [], activeSessionId: "s5", width: 520)
    let narrowCurrent = try renderSessionsCard(
      sessions: sessions, inquiries: [], activeSessionId: "s5", width: popoverWidth)
    let narrowOther = try renderSessionsCard(
      sessions: sessions, inquiries: [], activeSessionId: "s1", width: popoverWidth)

    // 1. 深さ 0〜4 の主表示名 x 座標が 12pt 刻みで等間隔に増える。
    let depthNames = ["メイン", "d1", "d2", "d3", roleName]
    let depthMinXs: [CGFloat] = try depthNames.map { name in
      let node = try XCTUnwrap(
        narrowCurrent.first { $0.text == name }, "深さ行 '\(name)' が描画される")
      return node.frame.minX
    }
    let indentStep = Theme.Layout.harnessPopoverSessionIndent
    for depth in 1..<depthMinXs.count {
      XCTAssertEqual(
        depthMinXs[depth] - depthMinXs[depth - 1], indentStep, accuracy: 1.0,
        "深さ \(depth - 1)→\(depth) のインデント差が \(indentStep)pt になる")
    }

    // 2. 幅 288pt 深さ 4 でも短い役割名と重複 ID が非省略で保護され、長いモデル名だけが縮んで収まる。
    let wideRole = try XCTUnwrap(wide.first { $0.text == roleName })
    let wideId = try XCTUnwrap(wide.first { $0.text == "s5" })
    let wideModel = try XCTUnwrap(wide.first { $0.text == longModel })
    let currentRole = try XCTUnwrap(narrowCurrent.first { $0.text == roleName })
    let currentId = try XCTUnwrap(narrowCurrent.first { $0.text == "s5" })
    let currentModel = try XCTUnwrap(narrowCurrent.first { $0.text == longModel })
    let otherModel = try XCTUnwrap(narrowOther.first { $0.text == longModel })

    XCTAssertEqual(
      currentRole.frame.width, wideRole.frame.width, accuracy: 0.5,
      "幅 288pt・深さ 4 でも短い役割名が長いモデル名より先に省略されない")
    XCTAssertEqual(
      currentId.frame.width, wideId.frame.width, accuracy: 0.5,
      "幅 288pt・深さ 4 でも重複時の識別用 ID が縮まない")
    XCTAssertGreaterThan(currentModel.frame.width, 0, "長いモデル名が 0pt 消失しない")
    XCTAssertLessThan(
      currentModel.frame.width, wideModel.frame.width, "長いモデル名側が優先して末尾省略される")
    XCTAssertLessThanOrEqual(
      currentModel.frame.maxX, popoverWidth + 1, "深さ 4 行がポップオーバー幅 288pt 内へ収まる")

    // 3. 現在閲覧中行にチェック印（9pt + 左余白 4pt = 13pt）が描画され、非現在行よりモデル名幅がその分狭い。
    XCTAssertGreaterThanOrEqual(
      otherModel.frame.width - currentModel.frame.width,
      Theme.Layout.harnessPopoverSessionCheckSize,
      "現在閲覧中行にのみ最小チェック印が配置される")
  }

  private func viewSummary(
    _ id: String,
    seq: Int,
    parent: String?,
    role: String? = nil,
    kind: HarnessAgentKind = .claude,
    model: String? = "claude-opus-4-7",
    state: HarnessSessionState = .idle,
    connected: Bool = true
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: seq, kind: kind, parentId: parent, role: role, roleSource: .user,
      model: model, state: state, isConnected: connected)
  }

  private func renderSessionsCard(
    sessions: [HarnessStreamSessionSummary],
    inquiries: [HarnessInquiry],
    activeSessionId: String,
    width: CGFloat
  ) throws -> [SessionTextNode] {
    let model = HarnessSessionsPaletteModel(
      workspaceId: UUID(), tabId: 1,
      snapshot: .init(sessions: sessions, inquiries: inquiries, activeSessionId: activeSessionId))
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: width, height: 340),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessSessionsPopoverCard(model: model, maxHeight: 320)
        .frame(width: width)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    defer { window.contentView = nil }
    hosting.layoutSubtreeIfNeeded()
    var collected: [SessionTextNode] = []
    pumpMain(
      until: {
        hosting.layoutSubtreeIfNeeded()
        let nodes = (try? self.accessibilityNodes(in: window)) ?? []
        collected = nodes.compactMap { node in
          guard node.role == .staticText, node.frame.width > 0 else { return nil }
          let text = (node.stringValue ?? node.title ?? "").trimmingCharacters(in: .whitespaces)
          guard !text.isEmpty else { return nil }
          return SessionTextNode(text: text, frame: node.frame)
        }
        return !collected.isEmpty
      }, "セッション一覧カードの AX 幾何計算が完了する")
    return collected
  }
}
