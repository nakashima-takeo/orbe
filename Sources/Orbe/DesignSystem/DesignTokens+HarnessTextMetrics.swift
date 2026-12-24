import AppKit
import SwiftUI

/// ハーネスの会話と入力欄の文字の倍率（%）で、トークンの書体と寸法を解決する値。
struct HarnessTextMetrics: Equatable {
  static let standard = HarnessTextMetrics(percent: 100)

  let percent: Int

  /// `withSize(_:)` は等幅数字の書体を、数字が等幅でない書体へ変えるため、記述子から作る。
  func nsFont(_ token: NSFont) -> NSFont {
    guard percent != Self.standard.percent else { return token }
    return NSFont(descriptor: token.fontDescriptor, size: length(token.pointSize)) ?? token
  }

  func font(_ token: NSFont) -> Font {
    Font(nsFont(token) as CTFont)
  }

  func length(_ token: CGFloat) -> CGFloat {
    token * (CGFloat(percent) / 100)
  }

  /// 縦に積む行の高さ。SwiftUI と TextKit が別々に積んでもずれないよう、整数 pt に丸める。
  func rowHeight(_ token: CGFloat) -> CGFloat {
    length(token).rounded()
  }

  /// 折り返さないコードの段落（コードブロックと diff 本文で共用）。
  func codeParagraph(lineHeight: CGFloat) -> NSMutableParagraphStyle {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight
    paragraph.lineBreakMode = .byClipping
    // 既定のタブ位置は個数に限りがあり、文字の大きさにも追従しないので、間隔だけで決める。
    paragraph.tabStops = []
    paragraph.defaultTabInterval = length(Theme.Layout.harnessCodeTabInterval)
    return paragraph
  }
}

private struct HarnessTextMetricsKey: EnvironmentKey {
  static let defaultValue = HarnessTextMetrics.standard
}

extension EnvironmentValues {
  /// 会話ストリームの根だけが注入する。注入の外（確認カードなど）は 100% で描く。
  var harnessTextMetrics: HarnessTextMetrics {
    get { self[HarnessTextMetricsKey.self] }
    set { self[HarnessTextMetricsKey.self] = newValue }
  }
}
