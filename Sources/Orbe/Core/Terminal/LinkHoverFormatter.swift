import Foundation

/// 端末リンクのホバー表示モデル（2 トーン分解・不可視文字可視化・省略後の最終ラン列）。
struct LinkHoverDisplay: Equatable {
  enum Tone: Equatable { case primary, secondary, muted, unsafe }

  struct Run: Equatable {
    let text: String
    let tone: Tone
  }

  enum Kind: Equatable {
    case web(schemeEndUnit: Int, hostStartUnit: Int, authorityEndUnit: Int)
    case file(filenameStartUnit: Int)
    case other
  }

  let runs: [Run]
  let kind: Kind
  let hasUnsafe: Bool
}

/// ホバー表示用の URL 2 トーン分解・不可視文字トークン化・構造保護の中央省略（純ロジック）。
/// 省略と幅計測は `LinkHoverFormatter+Fitting.swift` に分離する。
enum LinkHoverFormatter {
  private struct RunBuilder {
    private(set) var runs: [LinkHoverDisplay.Run] = []
    private(set) var unitCount = 0
    private(set) var hasUnsafe = false

    mutating func append(
      _ scalars: String.UnicodeScalarView.SubSequence, tone: LinkHoverDisplay.Tone
    ) {
      guard !scalars.isEmpty else { return }
      var normalScalars = String.UnicodeScalarView()
      func flushNormal() {
        guard !normalScalars.isEmpty else { return }
        let chunk = String(normalScalars)
        runs.append(.init(text: chunk, tone: tone))
        unitCount += chunk.count
        normalScalars = String.UnicodeScalarView()
      }
      for scalar in scalars {
        if UntrustedLink.isUnsafeCharacter(scalar) {
          flushNormal()
          runs.append(.init(text: UntrustedLink.escapeUnsafe(scalar), tone: .unsafe))
          unitCount += 1
          hasUnsafe = true
        } else {
          normalScalars.append(scalar)
        }
      }
      flushNormal()
    }
  }

  /// 生 URL を 2 トーン＋不可視文字トークン列へ分解する。
  static func parse(_ raw: String) -> LinkHoverDisplay {
    if let web = parseWeb(raw) { return web }
    if let file = parseFile(raw) { return file }
    return parseOther(raw)
  }

  // MARK: - URL 種別分解（RFC 3986 ASCII 区切りを unicodeScalars 単位で探索）

  private static func parseWeb(_ raw: String) -> LinkHoverDisplay? {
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

    let userinfo: String.UnicodeScalarView.SubSequence
    let hostPort: String.UnicodeScalarView.SubSequence
    if let at = authority.lastIndex(of: "@") {
      let afterAt = authority.index(after: at)
      userinfo = authority[..<afterAt]
      hostPort = authority[afterAt...]
    } else {
      userinfo = scalars[schemeEnd..<schemeEnd]
      hostPort = authority
    }
    guard !hostPort.isEmpty else { return parseOther(raw) }

    var builder = RunBuilder()
    builder.append(scalars[..<schemeEnd], tone: .muted)
    let schemeEndUnit = builder.unitCount
    builder.append(userinfo, tone: .secondary)
    let hostStartUnit = builder.unitCount
    builder.append(hostPort, tone: .primary)
    let authorityEndUnit = builder.unitCount
    builder.append(rest, tone: .secondary)
    return LinkHoverDisplay(
      runs: builder.runs,
      kind: .web(
        schemeEndUnit: schemeEndUnit, hostStartUnit: hostStartUnit,
        authorityEndUnit: authorityEndUnit),
      hasUnsafe: builder.hasUnsafe)
  }

  private static func parseFile(_ raw: String) -> LinkHoverDisplay? {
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

    var builder = RunBuilder()
    if pathAfterRoot.isEmpty {
      builder.append(scalars[..<schemeEnd], tone: .muted)
      builder.append(body, tone: .primary)
      builder.append(suffix, tone: .muted)
      return LinkHoverDisplay(runs: builder.runs, kind: .other, hasUnsafe: builder.hasUnsafe)
    }

    let (dirPart, namePart) = splitFilePath(pathAfterRoot)
    if body.first == "/" {
      builder.append(scalars[..<afterFirstSlash], tone: .muted)
      builder.append(dirPart, tone: .secondary)
    } else {
      builder.append(scalars[..<schemeEnd], tone: .muted)
      builder.append(body[..<namePart.startIndex], tone: .secondary)
    }
    let filenameStartUnit = builder.unitCount
    builder.append(namePart, tone: .primary)
    builder.append(suffix, tone: .muted)
    return LinkHoverDisplay(
      runs: builder.runs, kind: .file(filenameStartUnit: filenameStartUnit),
      hasUnsafe: builder.hasUnsafe)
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

  private static func parseOther(_ raw: String) -> LinkHoverDisplay {
    var builder = RunBuilder()
    builder.append(raw.unicodeScalars[...], tone: .primary)
    return LinkHoverDisplay(runs: builder.runs, kind: .other, hasUnsafe: builder.hasUnsafe)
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
}
