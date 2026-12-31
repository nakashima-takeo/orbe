import SwiftUI

enum TextWeight: Int {
  case regular = 4
  case medium, semibold, bold

  fileprivate var system: UIFont.Weight {
    switch self {
    case .regular: .regular
    case .medium: .medium
    case .semibold: .semibold
    case .bold: .bold
    }
  }
}

extension UIFont {
  // iOS は、標準の書体の日本語だけを約 0.93 倍に縮め、端末の言語によっては中国語の字形で描く。
  static func text(
    _ size: CGFloat, weight: TextWeight = .regular, isMono: Bool = false
  ) -> UIFont {
    let system: UIFont =
      isMono
      ? .monospacedSystemFont(ofSize: size, weight: weight.system)
      : .systemFont(ofSize: size, weight: weight.system)
    let japanese = UIFontDescriptor(name: "HiraginoSans-W\(weight.rawValue)", size: size)
    return UIFont(
      descriptor: system.fontDescriptor.addingAttributes([.cascadeList: [japanese]]), size: size)
  }
}

extension View {
  func textStyle(
    _ size: CGFloat, line: CGFloat, weight: TextWeight = .regular, isMono: Bool = false
  ) -> some View {
    let font = UIFont.text(size, weight: weight, isMono: isMono)
    // lineHeight(.exact) は、文字を行の中央でなく上に寄せて置く。
    let shift = (line + font.ascender + font.descender) / 2 - size
    return self.font(Font(font))
      .lineHeight(.exact(points: line))
      .padding(.top, shift)
      .padding(.bottom, -shift)
  }
}
