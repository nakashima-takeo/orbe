import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR の概要の絵は、本体（エディターの右の、一覧を出す領域）がどれほど狭くても区分の幅で組み、1 行に収まらない行は、
/// 区分の右端（ページの右の余白の手前）で切れる。ブランチの名前は中ほどを省き、それでも入らなければ、手元とのずれを
/// 次の行へ送る。
///
/// 壊れると何が起きるか。頭の行・ブランチの行・状態の表・未解決のスレッドのどれかの部品が区分の右端を越え、ページの右の
/// 余白や本体の外へ描かれる（状態の表とスレッドの行は、地の外へ字やボタンがはみ出す）。ずれの文が次の行へ送られず、
/// ブランチの札が読めない幅まで潰れる。
@MainActor
final class PrOverviewNarrowTests: OrbeTestCase {
  private let value = PrOverviewValue(
    head: PrOverviewValue.Head(
      number: 131, title: "エージェントのフックの登録と通知の経路を整理し、届いた順に配る", author: "mio",
      commitCount: 3, additions: 312, deletions: 148, isDraft: false,
      headRef: "feature/agent-hooks-registry-and-emit-buffer", baseRef: "release/2026-12-main",
      drift: .diverged(ahead: 2, behind: 1), descriptionOpen: false),
    status: PrOverviewValue.Status(
      results: try? PrFixtureResults(head: { "head" }).read().get(), failed: false, checksOpen: true
    ),
    threads: PrOverviewValue.Threads(
      unresolved: [
        PullRequestState.UnresolvedThread(
          thread: "t1", comment: "c1", path: "src/agent/StateHooks.swift",
          lines: GitHubLineRange(start: nil, end: GitHubLine(side: .new, line: 45)),
          author: "sora", firstLine: "オーバーレイを閉じたとき、端末へ first responder が戻ることをテストで固定したいです。",
          createdAt: Date(timeIntervalSince1970: 0), isPlaceable: true),
        PullRequestState.UnresolvedThread(
          thread: "t2", comment: "c2", path: "README.md", lines: nil, author: nil,
          firstLine: "行選択で未変更の行が含まれた場合の扱い", createdAt: Date(timeIntervalSince1970: 0),
          isPlaceable: false),
      ], resolved: 4, now: Date(timeIntervalSince1970: 600)),
    language: .ja)

  func testEveryPartStaysInsideTheSectionWidth() throws {
    XCTAssertNotNil(value.status.results, "前提: 結果がある")
    for width in [1100, 480, 320, 120] as [CGFloat] {
      let content = PrOverviewPicture.contentWidth(width)
      let sections = [
        PrOverviewPicture.head(value.head, hovered: nil, width: content, language: .ja),
        PrOverviewPicture.status(value.status, hovered: nil, width: content, language: .ja),
        try PrOverviewPicture.threads(
          XCTUnwrap(value.threads), hovered: nil, width: content, language: .ja),
      ]
      for section in sections {
        for element in section.layer.elements {
          XCTAssertLessThanOrEqual(
            Self.right(of: element), content + 0.5, "本体の幅 \(width): 区分の右端を越える部品がある")
        }
        for text in section.layer.texts {
          for line in text.typeset.lines {
            XCTAssertLessThanOrEqual(
              line.width, content + 0.5, "本体の幅 \(width): 題（選べる文）の行が区分の右端を越える")
          }
        }
      }
    }
  }

  /// 広ければブランチの行は 1 行、狭ければブランチの名前を中ほどで省き、ずれの文を次の行へ送る。
  func testNarrowBranchLineTruncatesNamesThenMovesTheDriftDown() {
    let head = PrOverviewValue.Head(
      number: 131, title: "題", author: nil, commitCount: 3, additions: 1, deletions: 1,
      isDraft: false, headRef: value.head.headRef, baseRef: value.head.baseRef, drift: .inSync,
      descriptionOpen: false)
    let wide = PrOverviewPicture.head(
      head, hovered: nil, width: PrOverviewPicture.contentWidth(1100), language: .ja)
    let narrow = PrOverviewPicture.head(
      head, hovered: nil, width: PrOverviewPicture.contentWidth(480), language: .ja)
    let texts = { (section: PrOverviewPicture.Section) in
      section.layer.elements.compactMap { element -> String? in
        guard case .text(let line) = element else { return nil }
        return line.runs.map(\.string).joined()
      }
    }
    XCTAssertTrue(texts(wide).contains(value.head.headRef), "広ければ名前は省かない")
    XCTAssertGreaterThan(narrow.height, wide.height, "狭ければずれの文を次の行へ送る")
    XCTAssertTrue(
      texts(narrow).contains { $0.hasPrefix("feat") && $0.contains("…") }, "狭ければ名前の中ほどを省く")
  }

  /// 要素の右端（字は組んだ幅で）。
  private static func right(of element: ZoneElement) -> CGFloat {
    switch element {
    case .box(let box): box.frame.maxX
    case .image(let image): image.frame.maxX
    case .button(let button): button.frame.maxX
    case .field(let field): field.frame.maxX
    case .text(let line): line.origin.x + ZoneTextLayout.width(line.runs)
    }
  }
}
