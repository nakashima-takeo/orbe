import Foundation

/// 承認プレビューの diff 切り詰め（共通先頭・末尾行の文脈保持トリム＋予算折半・UTF-8 スカラ境界切り詰め）。
extension HarnessTextSanitizer {
  private static let permissionDiffContextLines = 2

  private struct CommonPrefixScan {
    let oldAfter: String.UTF8View.Index
    let newAfter: String.UTF8View.Index
    let oldSliceStart: String.UTF8View.Index
    let newSliceStart: String.UTF8View.Index
    let didDrop: Bool
  }

  private struct CommonSuffixScan {
    let oldSliceEnd: String.UTF8View.Index
    let newSliceEnd: String.UTF8View.Index
    let didDrop: Bool
  }

  private struct TrimmedDiffEdges {
    let old: String
    let new: String
    let didTrim: Bool
  }

  static func sanitizePermissionDiff(
    path: String,
    oldText: String?,
    newText: String,
    remaining: Int
  ) -> SanitizedDiff? {
    let safePath = sanitizeApprovalIdentifierResult(path, limit: maxToolTitleLimit)
    guard let oldText else {
      let safeNew = truncateUTF8Scalars(newText, maxBytes: remaining)
      if safeNew.text.isEmpty, safeNew.truncated { return nil }
      return SanitizedDiff(
        item: .diff(path: safePath.text, oldText: nil, newText: safeNew.text),
        usedBytes: safeNew.bytes,
        bodyTruncated: safeNew.truncated,
        pathTruncated: safePath.truncated
      )
    }

    let candidateOld: String
    let candidateNew: String
    let trimmedEdges: Bool
    if oldText.utf8.count + newText.utf8.count > remaining {
      let trimmed = trimCommonEdgeLines(
        oldText: oldText, newText: newText, contextLines: permissionDiffContextLines)
      candidateOld = trimmed.old
      candidateNew = trimmed.new
      trimmedEdges = trimmed.didTrim
    } else {
      candidateOld = oldText
      candidateNew = newText
      trimmedEdges = false
    }

    let (safeOld, safeNew) = splitDiffTexts(
      oldText: candidateOld, newText: candidateNew, budget: remaining)
    if (safeOld.text.isEmpty && safeOld.truncated)
      || (safeNew.text.isEmpty && safeNew.truncated)
    {
      return nil
    }
    return SanitizedDiff(
      item: .diff(path: safePath.text, oldText: safeOld.text, newText: safeNew.text),
      usedBytes: safeOld.bytes + safeNew.bytes,
      bodyTruncated: trimmedEdges || safeOld.truncated || safeNew.truncated,
      pathTruncated: safePath.truncated
    )
  }

  private static func trimCommonEdgeLines(
    oldText: String,
    newText: String,
    contextLines: Int
  ) -> TrimmedDiffEdges {
    let oldUtf8 = oldText.utf8
    let newUtf8 = newText.utf8
    let prefix = scanCommonPrefixLines(
      oldUtf8: oldUtf8, newUtf8: newUtf8, contextLines: contextLines)
    if prefix.oldAfter == oldUtf8.endIndex && prefix.newAfter == newUtf8.endIndex {
      return TrimmedDiffEdges(old: oldText, new: newText, didTrim: false)
    }
    let suffix = scanCommonSuffixLines(
      oldUtf8: oldUtf8,
      newUtf8: newUtf8,
      oldMin: prefix.oldAfter,
      newMin: prefix.newAfter,
      contextLines: contextLines
    )
    guard prefix.didDrop || suffix.didDrop else {
      return TrimmedDiffEdges(old: oldText, new: newText, didTrim: false)
    }
    return TrimmedDiffEdges(
      old: String(oldText[prefix.oldSliceStart..<suffix.oldSliceEnd]),
      new: String(newText[prefix.newSliceStart..<suffix.newSliceEnd]),
      didTrim: true
    )
  }

  private static func scanCommonPrefixLines(
    oldUtf8: String.UTF8View,
    newUtf8: String.UTF8View,
    contextLines: Int
  ) -> CommonPrefixScan {
    var oldCursor = oldUtf8.startIndex
    var newCursor = newUtf8.startIndex
    var recentOldStarts: [String.UTF8View.Index] = []
    var recentNewStarts: [String.UTF8View.Index] = []
    var matchedCount = 0

    while oldCursor < oldUtf8.endIndex && newCursor < newUtf8.endIndex {
      let oldNext = nextLineEnd(in: oldUtf8, from: oldCursor)
      let newNext = nextLineEnd(in: newUtf8, from: newCursor)
      guard oldUtf8[oldCursor..<oldNext].elementsEqual(newUtf8[newCursor..<newNext]) else {
        break
      }
      if contextLines > 0 {
        if recentOldStarts.count == contextLines {
          recentOldStarts.removeFirst()
          recentNewStarts.removeFirst()
        }
        recentOldStarts.append(oldCursor)
        recentNewStarts.append(newCursor)
      }
      matchedCount += 1
      oldCursor = oldNext
      newCursor = newNext
    }
    return CommonPrefixScan(
      oldAfter: oldCursor,
      newAfter: newCursor,
      oldSliceStart: contextLines > 0 ? (recentOldStarts.first ?? oldCursor) : oldCursor,
      newSliceStart: contextLines > 0 ? (recentNewStarts.first ?? newCursor) : newCursor,
      didDrop: matchedCount > contextLines
    )
  }

  private static func scanCommonSuffixLines(
    oldUtf8: String.UTF8View,
    newUtf8: String.UTF8View,
    oldMin: String.UTF8View.Index,
    newMin: String.UTF8View.Index,
    contextLines: Int
  ) -> CommonSuffixScan {
    var oldEnd = oldUtf8.endIndex
    var newEnd = newUtf8.endIndex
    var recentOldEnds: [String.UTF8View.Index] = []
    var recentNewEnds: [String.UTF8View.Index] = []
    var matchedCount = 0

    while oldEnd > oldMin && newEnd > newMin {
      let oldPrev = previousLineStart(in: oldUtf8, before: oldEnd, limit: oldMin)
      let newPrev = previousLineStart(in: newUtf8, before: newEnd, limit: newMin)
      guard oldUtf8[oldPrev..<oldEnd].elementsEqual(newUtf8[newPrev..<newEnd]) else {
        break
      }
      if contextLines > 0 {
        if recentOldEnds.count == contextLines {
          recentOldEnds.removeFirst()
          recentNewEnds.removeFirst()
        }
        recentOldEnds.append(oldEnd)
        recentNewEnds.append(newEnd)
      }
      matchedCount += 1
      oldEnd = oldPrev
      newEnd = newPrev
    }
    return CommonSuffixScan(
      oldSliceEnd: contextLines > 0 ? (recentOldEnds.first ?? oldEnd) : oldEnd,
      newSliceEnd: contextLines > 0 ? (recentNewEnds.first ?? newEnd) : newEnd,
      didDrop: matchedCount > contextLines
    )
  }

  private static func nextLineEnd(
    in utf8: String.UTF8View,
    from start: String.UTF8View.Index
  ) -> String.UTF8View.Index {
    var cursor = start
    while cursor < utf8.endIndex {
      let isNewline = utf8[cursor] == 0x0A
      cursor = utf8.index(after: cursor)
      if isNewline { return cursor }
    }
    return cursor
  }

  private static func previousLineStart(
    in utf8: String.UTF8View,
    before end: String.UTF8View.Index,
    limit: String.UTF8View.Index
  ) -> String.UTF8View.Index {
    var cursor = utf8.index(before: end)
    if utf8[cursor] == 0x0A {
      guard cursor > limit else { return limit }
      cursor = utf8.index(before: cursor)
    }
    while true {
      if utf8[cursor] == 0x0A {
        return utf8.index(after: cursor)
      }
      guard cursor > limit else { return limit }
      cursor = utf8.index(before: cursor)
    }
  }

  private static func splitDiffTexts(
    oldText: String,
    newText: String,
    budget: Int
  ) -> (SanitizedPreviewText, SanitizedPreviewText) {
    let oldBytes = oldText.utf8.count
    let newBytes = newText.utf8.count
    if oldBytes + newBytes <= budget {
      return (
        SanitizedPreviewText(text: oldText, bytes: oldBytes, scanned: 0, truncated: false),
        SanitizedPreviewText(text: newText, bytes: newBytes, scanned: 0, truncated: false)
      )
    }
    let halfOld = budget / 2
    let halfNew = budget - halfOld
    let oldBudget: Int
    let newBudget: Int
    if oldBytes <= halfOld {
      oldBudget = oldBytes
      newBudget = budget - oldBudget
    } else if newBytes <= halfNew {
      newBudget = newBytes
      oldBudget = budget - newBudget
    } else {
      oldBudget = halfOld
      newBudget = halfNew
    }
    return (
      truncateUTF8Scalars(oldText, maxBytes: oldBudget),
      truncateUTF8Scalars(newText, maxBytes: newBudget)
    )
  }

  /// diff 本文は Trojan Source 等の可視化を `HarnessDiffBuilder` へ委ねるため文字を削らず UTF-8 スカラ境界で切り詰める。
  private static func truncateUTF8Scalars(
    _ raw: String,
    maxBytes: Int
  ) -> SanitizedPreviewText {
    guard !raw.isEmpty else {
      return SanitizedPreviewText(text: "", bytes: 0, scanned: 0, truncated: false)
    }
    if raw.utf8.count <= maxBytes {
      return SanitizedPreviewText(text: raw, bytes: raw.utf8.count, scanned: 0, truncated: false)
    }
    var usedBytes = 0
    let scalars = raw.unicodeScalars
    var index = scalars.startIndex
    while index < scalars.endIndex {
      let len = scalars[index].utf8.count
      if usedBytes + len > maxBytes {
        return SanitizedPreviewText(
          text: String(raw[..<index]), bytes: usedBytes, scanned: 0, truncated: true)
      }
      usedBytes += len
      index = scalars.index(after: index)
    }
    return SanitizedPreviewText(text: raw, bytes: usedBytes, scanned: 0, truncated: false)
  }
}
