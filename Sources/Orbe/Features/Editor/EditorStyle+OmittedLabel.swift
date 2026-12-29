import Foundation

extension EditorStyle {
  struct OmittedLabel: Sendable {
    private let ladder: [(unit: Double, suffix: String)]
    private let prefix: String
    private let suffix: String
    private let digits: [String]
    private let separator: String
    private let group: Int
    private let groupedFrom: Int
    private let decimal: String

    init(language: Language, locale: Locale) {
      ladder =
        language == .ja
        ? [(10_000, "万"), (100_000_000, "億")] : [(1_000, "K"), (1_000_000, "M"), (1e9, "B")]
      let template = L10n.string(.editorOmittedCharacters, language)
      let marker = template.range(of: "%@") ?? template.endIndex..<template.endIndex
      prefix = String(template[..<marker.lowerBound])
      suffix = String(template[marker.upperBound...])
      let format = Self.positionalFormat(locale)
      digits = (0...9).map { format.string(from: $0 as NSNumber) ?? String($0) }
      separator = format.groupingSeparator ?? ""
      group = max(1, format.groupingSize)
      let first = Int(pow(10, Double(group)))
      groupedFrom =
        format.groupingSize <= 0
        ? .max
        : format.string(from: first as NSNumber)?.contains(separator) == true
          ? group + 1 : group + 2
      decimal = format.decimalSeparator ?? "."
    }

    private static func positionalFormat(_ locale: Locale) -> NumberFormatter {
      let format = NumberFormatter()
      format.locale = locale
      format.numberStyle = .decimal
      guard format.groupingSeparator == nil else { return format }
      var latin = Locale.Components(locale: locale)
      latin.numberingSystem = "latn"
      let positional = NumberFormatter()
      positional.locale = Locale(components: latin)
      positional.numberStyle = .decimal
      return positional
    }

    func callAsFunction(_ count: Int) -> String {
      var value = integer(count)
      var index = ladder.lastIndex { Double(count) >= $0.unit }
      while let i = index {
        let tenths = Int((Double(count) / ladder[i].unit * 10).rounded())
        if i + 1 < ladder.count, Double(tenths) / 10 * ladder[i].unit >= ladder[i + 1].unit {
          index = i + 1
          continue
        }
        value =
          integer(tenths / 10) + (tenths % 10 == 0 ? "" : decimal + digits[tenths % 10])
          + ladder[i].suffix
        index = nil
      }
      return prefix + value + suffix
    }

    private func integer(_ value: Int) -> String {
      let places = String(value).utf8.map { Int($0) - 0x30 }
      var result = ""
      for (index, digit) in places.enumerated() {
        let below = places.count - index
        if index > 0, places.count >= groupedFrom, below % group == 0 {
          result += separator
        }
        result += digits[digit]
      }
      return result
    }
  }
}
