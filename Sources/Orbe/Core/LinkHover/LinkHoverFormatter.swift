import AppKit
import Foundation

/// リンクホバープレビュー描画専用モデル（省略確定後の最終ラン列と危険文字有無のみを保持）。
struct LinkHoverDisplay: Equatable {
  enum Tone: Equatable { case primary, secondary, muted, unsafe }

  struct Run: Equatable {
    let text: String
    let tone: Tone
  }

  let runs: [Run]
  let hasUnsafe: Bool
}

/// ホバー表示用の URL 2 トーン分解・不可視文字トークン化・構造保護の中央省略（純ロジック）。
/// 省略ロジックは `LinkHoverFormatter+Fitting.swift`・`LinkHoverFormatter+FileFitting.swift` に分離する。
enum LinkHoverFormatter {
  /// 省略・幅配分で不可分に扱う最小単位（通常書記素または `\u{XXXX}` トークン）。
  struct Unit: Equatable {
    let text: String
    let tone: LinkHoverDisplay.Tone
    let width: CGFloat
  }

  /// パース済み URL の構造境界（`Parsed.units` 上のインデックス）。
  enum Kind: Equatable {
    case web(schemeEnd: Int, hostStart: Int, authorityEnd: Int)
    case file(hostEnd: Int, filenameStart: Int, filenameEnd: Int)
    case other
  }

  /// パース・計測済みの中間表現。URL 変更時に 1 度だけ構築し、推定幅取得と省略で再利用する。
  struct Parsed: Equatable {
    let display: LinkHoverDisplay
    let kind: Kind
    let units: [Unit]
    let fullTextWidth: CGFloat

    var runs: [LinkHoverDisplay.Run] { display.runs }
    var hasUnsafe: Bool { display.hasUnsafe }
  }

  private static let lrmScalar: Unicode.Scalar = "\u{200E}"
  private static let lriScalar: Unicode.Scalar = "\u{2066}"
  private static let pdiScalar: Unicode.Scalar = "\u{2069}"

  /// 生 URL を 2 トーン＋不可視文字トークン列へ分解し、単位幅と実描画幅を計測して返す。
  static func parse(_ raw: String) -> Parsed {
    if let web = parseWeb(raw) { return web }
    if let file = parseFile(raw) { return file }
    return parseOther(raw)
  }

  /// チップ全体の推定幅（実描画幅＋左右パディング・枠・余裕）。キャッシュ済み幅から O(1) で算出する。
  static func estimatedChipWidth(for parsed: Parsed) -> CGFloat {
    ceil(parsed.fullTextWidth + LinkHoverPlacement.horizontalChrome)
  }

  /// 通常ランを URL 構文区切りおよび省略記号ごとに LRI…PDI で隔離し、区切り直後へ LRM を挿入する。
  /// ゼロ幅文字のみを挿入するため実描画幅を変えず、強 RTL 文字混在時のコンポーネント間逆転を防ぐ。
  static func bidiIsolatedText(_ text: String) -> String {
    guard !text.isEmpty else { return "" }
    var out = String.UnicodeScalarView()
    out.reserveCapacity(text.unicodeScalars.count + 8)
    var segment = String.UnicodeScalarView()
    func flushSegment() {
      guard !segment.isEmpty else { return }
      out.append(lriScalar)
      out.append(contentsOf: segment)
      out.append(pdiScalar)
      segment = String.UnicodeScalarView()
    }
    for scalar in text.unicodeScalars {
      if isBidiDelimiter(scalar) {
        flushSegment()
        out.append(scalar)
        out.append(lrmScalar)
      } else {
        segment.append(scalar)
      }
    }
    flushSegment()
    return String(out)
  }

  /// 実際の装飾ラン構成（`LinkHoverChip` と同一フォント・Bidi 隔離）を `CTLine` で測った実描画幅。
  static func measuredTextWidth(for runs: [LinkHoverDisplay.Run]) -> CGFloat {
    guard !runs.isEmpty else { return 0 }
    let attributed = NSMutableAttributedString(
      string: "\u{200E}", attributes: [.font: Theme.Typography.codeSmall])
    for run in runs {
      let isUnsafe = run.tone == .unsafe
      let text = isUnsafe ? run.text : bidiIsolatedText(run.text)
      let font = isUnsafe ? Theme.Typography.caption : Theme.Typography.codeSmall
      attributed.append(NSAttributedString(string: text, attributes: [.font: font]))
    }
    let line = CTLineCreateWithAttributedString(attributed)
    return CTLineGetTypographicBounds(line, nil, nil, nil)
  }

  static func measureUnit(_ text: String, tone: LinkHoverDisplay.Tone) -> CGFloat {
    let font = tone == .unsafe ? Theme.Typography.caption : Theme.Typography.codeSmall
    let attributed = NSAttributedString(string: text, attributes: [.font: font])
    let line = CTLineCreateWithAttributedString(attributed)
    return CTLineGetTypographicBounds(line, nil, nil, nil)
  }

  static func mergeRuns(_ units: [Unit]) -> [LinkHoverDisplay.Run] {
    var runs: [LinkHoverDisplay.Run] = []
    for unit in units {
      if unit.tone != .unsafe, let last = runs.last, last.tone == unit.tone {
        runs[runs.count - 1] = .init(text: last.text + unit.text, tone: last.tone)
      } else {
        runs.append(.init(text: unit.text, tone: unit.tone))
      }
    }
    return runs
  }

  // MARK: - URL 種別分解（RFC 3986 ASCII 区切りを unicodeScalars 単位で探索）

  private static func parseWeb(_ raw: String) -> Parsed? {
    let schemeLength: Int
    if hasASCIIPrefix(raw, "https://") {
      schemeLength = 8
    } else if hasASCIIPrefix(raw, "http://") {
      schemeLength = 7
    } else {
      return nil
    }
    let scalars = raw.unicodeScalars
    let schemeEnd = scalars.index(scalars.startIndex, offsetBy: schemeLength)
    let afterScheme = scalars[schemeEnd...]
    let authorityEnd =
      afterScheme.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? scalars.endIndex
    let authority = scalars[schemeEnd..<authorityEnd]
    let rest = scalars[authorityEnd...]

    let userinfoBody: String.UnicodeScalarView.SubSequence
    let atScalar: String.UnicodeScalarView.SubSequence
    let hostPort: String.UnicodeScalarView.SubSequence
    if let at = authority.lastIndex(of: "@") {
      let afterAt = authority.index(after: at)
      userinfoBody = authority[..<at]
      atScalar = authority[at..<afterAt]
      hostPort = authority[afterAt...]
    } else {
      userinfoBody = scalars[schemeEnd..<schemeEnd]
      atScalar = scalars[schemeEnd..<schemeEnd]
      hostPort = authority
    }
    guard !hostPort.isEmpty else { return parseOther(raw) }

    var builder = UnitBuilder()
    builder.append(scalars[..<schemeEnd], tone: .muted)
    let schemeEndUnit = builder.units.count
    builder.append(userinfoBody, tone: .secondary)
    builder.append(atScalar, tone: .secondary)
    let hostStartUnit = builder.units.count
    builder.append(hostPort, tone: .primary)
    let authorityEndUnit = builder.units.count
    builder.append(rest, tone: .secondary)
    return makeParsed(
      builder: builder,
      kind: .web(
        schemeEnd: schemeEndUnit, hostStart: hostStartUnit, authorityEnd: authorityEndUnit))
  }

  private static func parseFile(_ raw: String) -> Parsed? {
    guard hasASCIIPrefix(raw, "file://") else { return nil }
    let scalars = raw.unicodeScalars
    let schemeEnd = scalars.index(scalars.startIndex, offsetBy: 7)
    let afterScheme = scalars[schemeEnd...]
    let suffixStart = afterScheme.firstIndex { $0 == "?" || $0 == "#" } ?? scalars.endIndex
    let body = scalars[schemeEnd..<suffixStart]
    let suffix = scalars[suffixStart...]

    guard let firstSlash = body.firstIndex(of: "/") else { return parseOther(raw) }
    let afterFirstSlash = body.index(after: firstSlash)
    let pathAfterRoot = body[afterFirstSlash...]

    var builder = UnitBuilder()
    if pathAfterRoot.isEmpty {
      builder.append(scalars[..<schemeEnd], tone: .muted)
      builder.append(body, tone: .primary)
      builder.append(suffix, tone: .muted)
      return makeParsed(builder: builder, kind: .other)
    }

    let (dirPart, namePart) = splitFilePath(pathAfterRoot)
    let hostEndUnit: Int
    if body.first == "/" {
      builder.append(scalars[..<afterFirstSlash], tone: .muted)
      hostEndUnit = 0
      builder.append(dirPart, tone: .secondary)
    } else {
      builder.append(scalars[..<schemeEnd], tone: .muted)
      builder.append(body[..<firstSlash], tone: .secondary)
      hostEndUnit = builder.units.count
      builder.append(body[firstSlash..<namePart.startIndex], tone: .secondary)
    }
    let filenameStartUnit = builder.units.count
    builder.append(namePart, tone: .primary)
    let filenameEndUnit = builder.units.count
    builder.append(suffix, tone: .muted)
    return makeParsed(
      builder: builder,
      kind: .file(
        hostEnd: hostEndUnit, filenameStart: filenameStartUnit, filenameEnd: filenameEndUnit))
  }

  private static func splitFilePath(
    _ pathAfterRoot: String.UnicodeScalarView.SubSequence
  ) -> (String.UnicodeScalarView.SubSequence, String.UnicodeScalarView.SubSequence) {
    let searchRange = pathAfterRoot.last == "/" ? pathAfterRoot.dropLast() : pathAfterRoot
    guard let lastSlash = searchRange.lastIndex(of: "/") else {
      return (pathAfterRoot[..<pathAfterRoot.startIndex], pathAfterRoot)
    }
    let nameStart = pathAfterRoot.index(after: lastSlash)
    return (pathAfterRoot[..<nameStart], pathAfterRoot[nameStart...])
  }

  private static func parseOther(_ raw: String) -> Parsed {
    var builder = UnitBuilder()
    builder.append(raw.unicodeScalars[...], tone: .primary)
    return makeParsed(builder: builder, kind: .other)
  }

  private static func makeParsed(builder: UnitBuilder, kind: Kind) -> Parsed {
    let runs = mergeRuns(builder.units)
    let display = LinkHoverDisplay(runs: runs, hasUnsafe: builder.hasUnsafe)
    let fullWidth = measuredTextWidth(for: runs)
    return Parsed(display: display, kind: kind, units: builder.units, fullTextWidth: fullWidth)
  }

  private static func hasASCIIPrefix(_ text: String, _ lowerPrefix: String) -> Bool {
    var a = text.utf8.makeIterator()
    for expected in lowerPrefix.utf8 {
      guard let actual = a.next() else { return false }
      let lowered = (actual >= 65 && actual <= 90) ? actual + 32 : actual
      if lowered != expected { return false }
    }
    return true
  }

  private static func isBidiDelimiter(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x2F, 0x40, 0x3A, 0x2E, 0x3F, 0x23, 0x26, 0x3D, 0x3B, 0x5C, 0x2026:
      return true
    default:
      return false
    }
  }
}

private struct UnitBuilder {
  private(set) var units: [LinkHoverFormatter.Unit] = []
  private(set) var hasUnsafe = false
  private var normalWidths: [String: CGFloat] = [:]
  private var unsafeWidths: [String: CGFloat] = [:]

  mutating func append(
    _ scalars: String.UnicodeScalarView.SubSequence, tone: LinkHoverDisplay.Tone
  ) {
    guard !scalars.isEmpty else { return }
    var normalScalars = String.UnicodeScalarView()
    func flushNormal() {
      guard !normalScalars.isEmpty else { return }
      for ch in String(normalScalars) {
        let text = String(ch)
        units.append(.init(text: text, tone: tone, width: measureNormal(text)))
      }
      normalScalars = String.UnicodeScalarView()
    }
    for scalar in scalars {
      if UntrustedLink.isUnsafeCharacter(scalar) {
        flushNormal()
        let escaped = UntrustedLink.escapeUnsafe(scalar)
        units.append(.init(text: escaped, tone: .unsafe, width: measureUnsafe(escaped)))
        hasUnsafe = true
      } else {
        normalScalars.append(scalar)
      }
    }
    flushNormal()
  }

  private mutating func measureNormal(_ text: String) -> CGFloat {
    if let cached = normalWidths[text] { return cached }
    let width = LinkHoverFormatter.measureUnit(text, tone: .primary)
    normalWidths[text] = width
    return width
  }

  private mutating func measureUnsafe(_ text: String) -> CGFloat {
    if let cached = unsafeWidths[text] { return cached }
    let width = LinkHoverFormatter.measureUnit(text, tone: .unsafe)
    unsafeWidths[text] = width
    return width
  }
}
