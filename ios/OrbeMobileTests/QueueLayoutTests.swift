import SwiftUI
import Testing

@testable import OrbeMobile

@MainActor struct QueueLayoutTests {
  nonisolated static let large = CGSize(width: 402, height: 874)

  @Test(
    "10 件の一覧を開いても、入力欄と送信ボタンは縮まずに収まり、本文に知らせを出せる高さが残り、入り切らない予約はスクロールする",
    arguments: [CGSize(width: 375, height: 650), CGSize(width: 320, height: 550)])
  func openQueue(area: CGSize) async throws {
    let plain = try await Layout(.working, lines: 6, in: Self.large)
    let shown = try await Layout(.queuedFull, lines: 6, in: area)
    #expect(shown.input.matches(plain.input))
    #expect(shown.content.height > .noticeAreaHeight - Layout.tolerance)
    #expect(try #require(shown.queue).height > 100)
  }

  @Test(
    "キーボードを出していても、入力欄と送信ボタンは縮まずに収まり、予約の行は、入る高さがあるときだけ出す",
    arguments: [
      ((CGSize(width: 375, height: 380), 6), true), ((CGSize(width: 320, height: 280), 4), true),
      ((CGSize(width: 320, height: 260), 6), false),
    ] as [((CGSize, Int), Bool)])
  func closedQueue(area: (size: CGSize, lines: Int), showsRow: Bool) async throws {
    let plain = try await Layout(.working, lines: area.lines, in: Self.large)
    let shown = try await Layout(.queuedMore, lines: area.lines, in: area.size)
    #expect(shown.input.matches(plain.input))
    #expect((shown.gap > plain.gap + Layout.tolerance) == showsRow)
  }

  @Test("回答のボタンは、予約があっても、同じ位置に同じ見た目で出す") func answersStay() async throws {
    let subject = Subject.tab(SampleData.emitTab)
    let plain = await ShownScreen(subject, in: SampleScreen.emit.makeState())
    let queued = await ShownScreen(subject, in: SampleScreen.queuedWait.makeState())
    let top = plain.frame(of: try #require(plain.content)).maxY
    #expect(queued.frame(of: try #require(queued.content)).maxY < top)
    let buttons = try (plain.pixels(below: top), queued.pixels(below: top))
    try #require(buttons.0.count == buttons.1.count)
    #expect(zip(buttons.0, buttons.1).allSatisfy { abs(Int($0) - Int($1)) < 16 })
  }
}

@MainActor private struct Layout {
  nonisolated static let tolerance: CGFloat = 1

  struct Input {
    let height: CGFloat
    let bottom: CGFloat

    func matches(_ other: Input) -> Bool {
      abs(height - other.height) < tolerance && abs(bottom - other.bottom) < tolerance
    }
  }

  let content: CGRect
  let queue: CGRect?
  let input: Input
  let gap: CGFloat

  init(_ screen: SampleScreen, lines: Int, in size: CGSize) async throws {
    let state = screen.makeState()
    let tab = SampleData.rendererTab
    state[instruction: tab].text = Array(repeating: "英語版も更新", count: lines)
      .joined(separator: "\n")
    let shown = await ShownScreen(.tab(tab), in: state, size: size)
    content = shown.frame(of: try #require(shown.content))
    queue = shown.queue.map(shown.frame)
    let frame = shown.frame(of: try #require(shown.input))
    input = Input(height: frame.height, bottom: size.height - frame.maxY)
    gap = frame.minY - content.maxY
  }
}
