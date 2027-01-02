import SwiftUI
import Testing

@testable import OrbeMobile

@MainActor struct QueueLayoutTests {
  nonisolated static let large = CGSize(width: 402, height: 874)
  nonisolated static let medium = CGSize(width: 375, height: 667 - 20)
  nonisolated static let small = CGSize(width: 320, height: 568 - 20)
  nonisolated static let keyboardHeight: CGFloat = 268

  private let rowHeight: CGFloat = 45

  @Test(
    "10 件の一覧を開いても、入力欄と送信ボタンは縮まずに収まり、本文に知らせの高さが残り、予約の行だけがスクロールする",
    arguments: [(medium, 4), (small, 2)], [2, 6])
  func openQueue(area: (size: CGSize, rows: Int), lines: Int) async throws {
    let plain = try await Shown(.working, lines: lines, in: Self.large)
    let shown = try await Shown(.queuedFull, lines: lines, in: area.size)
    #expect(shown.inputHeight == plain.inputHeight)
    #expect(shown.inputBottom == plain.inputBottom)
    #expect(shown.body.height >= .noticeAreaHeight)
    let list = try #require(shown.list)
    #expect(list.height >= CGFloat(area.rows) * 60)
  }

  @Test(
    "キーボードを出していても、入力欄と送信ボタンは縮まずに収まり、予約の行は、入る高さがあるときだけ出す",
    arguments: [
      Keyboard(height: medium.height - keyboardHeight, lines: 6, showsRow: true),
      Keyboard(height: small.height - keyboardHeight, lines: 4, showsRow: true),
      Keyboard(height: small.height - keyboardHeight - 4, lines: 6, showsRow: false),
    ])
  func closedQueue(keyboard: Keyboard) async throws {
    let plain = try await Shown(.working, lines: keyboard.lines, in: Self.large)
    let size = CGSize(width: Self.small.width, height: keyboard.height)
    let shown = try await Shown(.queuedMore, lines: keyboard.lines, in: size)
    #expect(shown.inputHeight == plain.inputHeight)
    #expect(shown.inputBottom == plain.inputBottom)
    #expect((shown.gap > plain.gap + 30) == keyboard.showsRow)
  }

  struct Keyboard {
    let height: CGFloat
    let lines: Int
    let showsRow: Bool
  }

  @Test("回答のボタンは、予約の有無で位置が変わらない") func answersStay() async throws {
    let plain = try await Shown(.emit, in: Self.large)
    let queued = try await Shown(.queuedWait, in: Self.large)
    #expect(plain.body.height - queued.body.height == rowHeight)
  }
}

@MainActor private struct Shown {
  let body: CGRect
  let list: CGRect?
  let inputHeight: CGFloat?
  let inputBottom: CGFloat?
  let gap: CGFloat

  init(_ screen: SampleScreen, lines: Int = 1, in size: CGSize) async throws {
    let state = screen.makeState()
    guard case .detail(.tab(let tab)) = state.path.last else { throw CancellationError() }
    state[instruction: tab].text = Array(repeating: "英語版も更新", count: lines)
      .joined(separator: "\n")
    let host = UIHostingController(
      rootView: VStack(spacing: 0) { DetailScreen(subject: .tab(tab)) }
        .environment(state)
        .frame(width: size.width, height: size.height)
        .ignoresSafeArea())
    let view: UIView = host.view
    view.frame = CGRect(origin: .zero, size: size)
    for _ in 0..<8 {
      view.setNeedsLayout()
      view.layoutIfNeeded()
      host._render(seconds: 0.02)
      try await Task.sleep(for: .milliseconds(20))
    }
    let scrollViews = Self.scrollViews(in: view)
    let others = scrollViews.filter { !($0 is UITextView) }
      .map { $0.convert($0.bounds, to: view) }
    body = try #require(others.first { $0.width == size.width })
    list = others.first { $0.width < size.width }
    let input = scrollViews.first { $0 is UITextView }.map { $0.convert($0.bounds, to: view) }
    inputHeight = input?.height
    inputBottom = input.map { size.height - $0.maxY }
    gap = (input?.minY ?? 0) - body.maxY
  }

  private static func scrollViews(in view: UIView) -> [UIScrollView] {
    view.subviews.flatMap { scrollViews(in: $0) } + [view as? UIScrollView].compactMap(\.self)
  }
}
