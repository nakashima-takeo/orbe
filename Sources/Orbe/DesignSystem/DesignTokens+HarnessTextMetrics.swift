import AppKit
import SwiftUI

struct HarnessTextMetrics: Equatable {
  static let standard = HarnessTextMetrics(percent: 100)

  let percent: Int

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

  func rowHeight(_ token: CGFloat) -> CGFloat {
    length(token).rounded()
  }

  func codeParagraph(lineHeight: CGFloat) -> NSMutableParagraphStyle {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight
    paragraph.lineBreakMode = .byClipping
    paragraph.tabStops = []
    paragraph.defaultTabInterval = length(Theme.Layout.harnessCodeTabInterval)
    return paragraph
  }
}

private struct HarnessTextMetricsKey: EnvironmentKey {
  static let defaultValue = HarnessTextMetrics.standard
}

extension EnvironmentValues {
  var harnessTextMetrics: HarnessTextMetrics {
    get { self[HarnessTextMetricsKey.self] }
    set { self[HarnessTextMetricsKey.self] = newValue }
  }
}
