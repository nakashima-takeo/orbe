import AppKit

/// 境界 `kern` 計算済みの 1 インライン描画片。
struct HarnessInlineSegment: Equatable {
  let text: String
  let style: HarnessMarkdownInlineStyle
  let link: HarnessInlineLinkTarget?
  let chipId: Int?
  let linkId: Int?
  let trailingKern: CGFloat
}

/// フォント実測空白幅から 6 種のインラインコード隣接パターンの境界 `kern` を解く純関数群。
enum HarnessInlineCodeSpacing {
  /// コードチップと隣の字の間に要る幅。
  static func singleGap(_ textMetrics: HarnessTextMetrics) -> CGFloat {
    textMetrics.length(
      Theme.Layout.harnessMdInlineCodePadX + Theme.Layout.harnessMdInlineCodeOuterGap)
  }

  /// 隣り合うコードチップの字の間に要る幅。
  static func doubleGap(_ textMetrics: HarnessTextMetrics) -> CGFloat {
    textMetrics.length(
      Theme.Layout.harnessMdInlineCodePadX * 2 + Theme.Layout.harnessMdInlineCodeOuterGap)
  }

  static func characterWidth(_ character: Character, font: NSFont) -> CGFloat {
    (String(character) as NSString).size(withAttributes: [.font: font]).width
  }

  /// `[HarnessMarkdownInlineRun]` を境界 `kern` 付きの描画セグメント列へ展開する。
  /// `\n` 境界には `kern` を付与しない。`run.linkId` が与えられていればそれを引き継ぎ、
  /// 単体テスト等で未採番のリンクランには衝突しない決定論的 ID を補う。
  /// `resolvedPaths` は、書かれたパスのうち実在したものの絶対パス。無いパスの候補はリンクにしない。
  static func buildSegments(
    from rawRuns: [HarnessMarkdownInlineRun],
    baseFont: NSFont,
    textMetrics: HarnessTextMetrics,
    resolvedPaths: [String: String] = [:]
  ) -> [HarnessInlineSegment] {
    let runs = rawRuns.filter { !$0.text.isEmpty }
    guard !runs.isEmpty else { return [] }
    let spaceWidth = characterWidth(" ", font: baseFont)
    let kerns = computeTrailingKerns(
      for: runs, baseFont: baseFont, spaceWidth: spaceWidth, textMetrics: textMetrics)

    var segments: [HarnessInlineSegment] = []
    segments.reserveCapacity(runs.count * 2)
    var nextChipId = 0
    var nextFallbackLinkId = (runs.compactMap(\.linkId).max() ?? -1) + 1
    for (index, run) in runs.enumerated() {
      let isCode = run.style.contains(.code)
      let chipId: Int? = isCode ? nextChipId : nil
      if isCode { nextChipId += 1 }
      let link = run.link.flatMap { target(of: $0, resolvedPaths: resolvedPaths) }
      let linkId: Int?
      if link != nil {
        if let assigned = run.linkId {
          linkId = assigned
        } else {
          linkId = nextFallbackLinkId
          nextFallbackLinkId += 1
        }
      } else {
        linkId = nil
      }

      let kern = kerns[index]
      if kern > 0, run.text.count > 1 {
        let head = String(run.text.dropLast())
        let tail = String(run.text.suffix(1))
        segments.append(
          HarnessInlineSegment(
            text: head, style: run.style, link: link,
            chipId: chipId, linkId: linkId, trailingKern: 0))
        segments.append(
          HarnessInlineSegment(
            text: tail, style: run.style, link: link,
            chipId: chipId, linkId: linkId, trailingKern: kern))
      } else {
        segments.append(
          HarnessInlineSegment(
            text: run.text, style: run.style, link: link,
            chipId: chipId, linkId: linkId, trailingKern: kern))
      }
    }
    return segments
  }

  private static func target(
    of link: HarnessMarkdownLink, resolvedPaths: [String: String]
  ) -> HarnessInlineLinkTarget? {
    switch link {
    case .web(let url): .web(url)
    case .localPath(let reference):
      resolvedPaths[reference.path].map { .file(path: $0, position: reference.position) }
    }
  }

  private static func computeTrailingKerns(
    for runs: [HarnessMarkdownInlineRun],
    baseFont: NSFont,
    spaceWidth: CGFloat,
    textMetrics: HarnessTextMetrics
  ) -> [CGFloat] {
    var kerns = Array(repeating: CGFloat(0), count: runs.count)
    guard runs.count >= 2 else { return kerns }
    let singleGap = singleGap(textMetrics)
    let doubleGap = doubleGap(textMetrics)
    for index in 0..<(runs.count - 1) {
      let current = runs[index]
      let next = runs[index + 1]
      guard let lastChar = current.text.last, let firstChar = next.text.first,
        !lastChar.isNewline, !firstChar.isNewline
      else { continue }

      let currentIsCode = current.style.contains(.code)
      let nextIsCode = next.style.contains(.code)

      if !currentIsCode, nextIsCode {
        if isSingleHorizontalSpace(current.text), index > 0,
          runs[index - 1].style.contains(.code),
          !(runs[index - 1].text.last?.isNewline ?? true)
        {
          let w = lastChar == " " ? spaceWidth : characterWidth(lastChar, font: baseFont)
          kerns[index] = max(0, doubleGap - w) / 2
        } else if lastChar.isWhitespace {
          let w = lastChar == " " ? spaceWidth : characterWidth(lastChar, font: baseFont)
          kerns[index] = max(0, singleGap - w)
        } else {
          kerns[index] = singleGap
        }
      } else if currentIsCode, !nextIsCode {
        if isSingleHorizontalSpace(next.text), index + 2 < runs.count,
          runs[index + 2].style.contains(.code),
          !(runs[index + 2].text.first?.isNewline ?? true)
        {
          let w = firstChar == " " ? spaceWidth : characterWidth(firstChar, font: baseFont)
          kerns[index] = max(0, doubleGap - w) / 2
        } else if firstChar.isWhitespace {
          let w = firstChar == " " ? spaceWidth : characterWidth(firstChar, font: baseFont)
          kerns[index] = max(0, singleGap - w)
        } else {
          kerns[index] = singleGap
        }
      } else if currentIsCode, nextIsCode {
        kerns[index] = doubleGap
      }
    }
    return kerns
  }

  private static func isSingleHorizontalSpace(_ text: String) -> Bool {
    text.count == 1 && text.first.map { $0.isWhitespace && !$0.isNewline } == true
  }
}
