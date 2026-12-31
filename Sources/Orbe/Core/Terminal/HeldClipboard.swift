import AppKit

// 待たせている入力を受けた時点の、クリップボードの文字列。同じ中身のときに受けた入力どうしで共有する。
final class HeldClipboard {
  // 待たせた入力を渡している間の、クリップボードの読み取りに答える中身。
  nonisolated(unsafe) static var current: HeldClipboard?

  private let changeCount = Ghostty.pasteboard.changeCount
  // 待たせた入力が書き込むと、その後の入力から見た中身も変わる。
  var text = Ghostty.pasteboard.string(forType: .string)

  var isUpToDate: Bool { changeCount == Ghostty.pasteboard.changeCount }
}
