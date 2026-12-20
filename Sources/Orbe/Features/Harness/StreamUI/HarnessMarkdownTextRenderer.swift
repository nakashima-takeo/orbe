import AppKit
import SwiftUI

/// 描画時にインラインコードの連続ランを識別する `TextAttribute`。
struct HarnessInlineCodeAttribute: TextAttribute {
  let chipId: Int
}

/// リンク下線描画およびホバーヒット採取の対象ランを識別する `TextAttribute`（リンク内コードチップの下にも引く）。
struct HarnessLinkAttribute: TextAttribute {
  let linkGroupId: Int
  let url: URL
}

/// 境界 `kern` を付与した末尾 1 文字ランへ共通付与する `TextAttribute`。
/// CoreText / SwiftUI `Text` は行中・折り返し行末・末尾のいずれでも `typographicBounds` に `kern` を含めるため、
/// チップ右端・リンク下線右端・キャレット起点はいずれもこの属性値を差し引いて厳密な文字右端を求める。
struct HarnessBoundaryKernAttribute: TextAttribute {
  let kern: CGFloat
}

/// インラインコードチップ・常時リンク下線・リンクヒット矩形採取・生成中キャレットを 1 パスで描く `TextRenderer`。
/// SwiftUI の `displayPadding` はレイアウト折り返し幅や右揃え位置にも加算されてしまうため既定（0）のままにし、
/// チップ余白・キャレットはテキスト境界の外側へ直接描く。
struct HarnessMarkdownTextRenderer: TextRenderer {
  let isCaretVisible: Bool
  var hoveredLinkGroupId: Int?
  var hitStorage: HarnessLinkHitStorage?

  private static let chipPadX = Theme.Layout.harnessMdInlineCodePadX
  private static let chipPadY = Theme.Layout.harnessMdInlineCodePadY
  private static let chipRadius = Theme.Layout.harnessMdInlineCodeRadius

  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    var collectedHitRects: [HarnessLinkHitRect] = []
    for line in layout {
      drawCodeChips(in: line, context: &context)
      context.draw(line)
      drawLinkUnderlines(in: line, context: &context)
      if hitStorage != nil {
        collectLinkHitRects(in: line, into: &collectedHitRects)
      }
    }
    if let hitStorage {
      MainActor.assumeIsolated { hitStorage.replace(collectedHitRects) }
    }
    if isCaretVisible, let lastLine = layout.last {
      drawCaret(after: lastLine, context: &context)
    }
  }

  private func drawCodeChips(in line: Text.Layout.Line, context: inout GraphicsContext) {
    let runs = Array(line)
    var index = 0
    while index < runs.count {
      guard let chipId = runs[index][HarnessInlineCodeAttribute.self]?.chipId else {
        index += 1
        continue
      }
      var end = index + 1
      while end < runs.count, runs[end][HarnessInlineCodeAttribute.self]?.chipId == chipId {
        end += 1
      }
      let firstRect = runs[index].typographicBounds.rect
      let lastRun = runs[end - 1]
      let lastRect = lastRun.typographicBounds.rect
      let kern = lastRun[HarnessBoundaryKernAttribute.self]?.kern ?? 0
      let minX = firstRect.minX
      let maxX = max(minX, lastRect.maxX - kern)
      var minY = firstRect.minY
      var maxY = firstRect.maxY
      for runIndex in (index + 1)..<end {
        let r = runs[runIndex].typographicBounds.rect
        minY = min(minY, r.minY)
        maxY = max(maxY, r.maxY)
      }
      let chipRect = CGRect(
        x: minX - Self.chipPadX,
        y: minY - Self.chipPadY,
        width: (maxX - minX) + Self.chipPadX * 2,
        height: (maxY - minY) + Self.chipPadY * 2
      )
      context.fill(
        Path(roundedRect: chipRect, cornerRadius: Self.chipRadius),
        with: .color(Color.theme.harnessMdInlineCodeBg)
      )
      let inset = Theme.Stroke.hairline / 2
      let borderRect = chipRect.insetBy(dx: inset, dy: inset)
      context.stroke(
        Path(roundedRect: borderRect, cornerRadius: max(0, Self.chipRadius - inset)),
        with: .color(Color.theme.harnessMdInlineCodeBorder),
        lineWidth: Theme.Stroke.hairline
      )
      index = end
    }
  }

  private func drawLinkUnderlines(in line: Text.Layout.Line, context: inout GraphicsContext) {
    let runs = Array(line)
    let textUnderlineY =
      line.typographicBounds.origin.y + Theme.Layout.harnessMdLinkUnderlineOffset
    var index = 0
    while index < runs.count {
      guard let link = runs[index][HarnessLinkAttribute.self] else {
        index += 1
        continue
      }
      let chipId = runs[index][HarnessInlineCodeAttribute.self]?.chipId
      var end = index + 1
      while end < runs.count,
        runs[end][HarnessLinkAttribute.self]?.linkGroupId == link.linkGroupId,
        runs[end][HarnessInlineCodeAttribute.self]?.chipId == chipId
      {
        end += 1
      }
      let minX = runs[index].typographicBounds.rect.minX
      let lastRun = runs[end - 1]
      let kern = lastRun[HarnessBoundaryKernAttribute.self]?.kern ?? 0
      let maxX = max(minX, lastRun.typographicBounds.rect.maxX - kern)
      let underlineY: CGFloat
      if chipId != nil {
        var chipMaxY = runs[index].typographicBounds.rect.maxY
        for runIndex in (index + 1)..<end {
          chipMaxY = max(chipMaxY, runs[runIndex].typographicBounds.rect.maxY)
        }
        underlineY = chipMaxY + Self.chipPadY + Theme.Space.hair
      } else {
        underlineY = textUnderlineY
      }
      if maxX > minX {
        let color =
          link.linkGroupId == hoveredLinkGroupId
          ? Color.theme.accentBright : Color.theme.harnessMdLinkUnderline
        context.fill(
          Path(
            CGRect(
              x: minX, y: underlineY, width: maxX - minX, height: Theme.Stroke.hairline)),
          with: .color(color)
        )
      }
      index = end
    }
  }

  private func collectLinkHitRects(
    in line: Text.Layout.Line, into rects: inout [HarnessLinkHitRect]
  ) {
    let runs = Array(line)
    let lineRect = line.typographicBounds.rect
    let textUnderlineBottom =
      line.typographicBounds.origin.y + Theme.Layout.harnessMdLinkUnderlineOffset
      + Theme.Stroke.hairline
    var index = 0
    while index < runs.count {
      guard let link = runs[index][HarnessLinkAttribute.self] else {
        index += 1
        continue
      }
      var end = index + 1
      while end < runs.count,
        runs[end][HarnessLinkAttribute.self]?.linkGroupId == link.linkGroupId
      {
        end += 1
      }
      let firstIsCode = runs[index][HarnessInlineCodeAttribute.self] != nil
      let lastRun = runs[end - 1]
      let lastIsCode = lastRun[HarnessInlineCodeAttribute.self] != nil
      let kern = lastRun[HarnessBoundaryKernAttribute.self]?.kern ?? 0
      let minX = runs[index].typographicBounds.rect.minX - (firstIsCode ? Self.chipPadX : 0)
      let maxX = max(
        minX,
        lastRun.typographicBounds.rect.maxX - kern + (lastIsCode ? Self.chipPadX : 0))
      var minY = lineRect.minY
      var maxY = max(lineRect.maxY, textUnderlineBottom)
      for runIndex in index..<end {
        let r = runs[runIndex].typographicBounds.rect
        minY = min(minY, r.minY)
        if runs[runIndex][HarnessInlineCodeAttribute.self] != nil {
          minY = min(minY, r.minY - Self.chipPadY)
          maxY = max(maxY, r.maxY + Self.chipPadY + Theme.Space.hair + Theme.Stroke.hairline)
        } else {
          maxY = max(maxY, r.maxY)
        }
      }
      if maxX > minX, maxY > minY {
        rects.append(
          HarnessLinkHitRect(
            linkGroupId: link.linkGroupId,
            url: link.url,
            rect: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)))
      }
      index = end
    }
  }

  private func drawCaret(after line: Text.Layout.Line, context: inout GraphicsContext) {
    let bounds = line.typographicBounds
    let trailingX: CGFloat
    if let lastRun = Array(line).last {
      let kern = lastRun[HarnessBoundaryKernAttribute.self]?.kern ?? 0
      let chipTail = lastRun[HarnessInlineCodeAttribute.self] != nil ? Self.chipPadX : 0
      trailingX = max(bounds.origin.x, lastRun.typographicBounds.rect.maxX - kern) + chipTail
    } else {
      trailingX = bounds.origin.x + bounds.width
    }
    let rect = StreamingCaretTextRenderer.caretRect(trailingX: trailingX, lineBounds: bounds)
    context.fill(
      Path(roundedRect: rect, cornerRadius: Theme.Layout.harnessStreamCaretRadius),
      with: .color(Color.theme.stateWorking)
    )
  }
}
