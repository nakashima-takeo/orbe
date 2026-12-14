import Foundation

/// 展開ログボディの件数・バイト数・行数上限と出力無害化を一元適用するビルダ。
extension HarnessStreamEntryMapper {
  struct BodyBuilder {
    private var blocks: [HarnessStreamLogItem.BodyBlock] = []
    private var usedTextBytes = 0
    private var usedTextLines = 0
    private var usedScannedScalars = 0
    private var isTextExhausted = false
    private var truncated = false

    var canAcceptBlock: Bool {
      blocks.count < HarnessStreamEntryMapper.maxBodyBlocks
    }

    var canAcceptText: Bool {
      canAcceptBlock && !isTextExhausted
        && usedTextBytes < HarnessStreamEntryMapper.maxBodyTextBytes
        && usedTextLines < HarnessStreamEntryMapper.maxBodyTextLines
        && usedScannedScalars < HarnessStreamEntryMapper.maxBodyScanScalars
    }

    var remainingTextBytes: Int {
      max(0, HarnessStreamEntryMapper.maxBodyTextBytes - usedTextBytes)
    }

    var remainingTextLines: Int {
      max(0, HarnessStreamEntryMapper.maxBodyTextLines - usedTextLines)
    }

    var remainingScanScalars: Int {
      max(0, HarnessStreamEntryMapper.maxBodyScanScalars - usedScannedScalars)
    }

    mutating func markTruncated() {
      truncated = true
    }

    mutating func appendProse(_ raw: String) {
      appendText(raw, isCode: false)
    }

    mutating func appendProse(
      _ build: (inout HarnessTextSanitizer.BoundedOutputBuilder) -> Void
    ) {
      guard canAcceptText else {
        isTextExhausted = true
        truncated = true
        return
      }
      var writer = HarnessTextSanitizer.BoundedOutputBuilder(
        maxBytes: remainingTextBytes,
        maxLines: remainingTextLines,
        maxScanned: remainingScanScalars
      )
      build(&writer)
      commitTextResult(writer.finish(), isCode: false)
    }

    mutating func appendCode(_ raw: String) {
      appendText(raw, isCode: true)
    }

    mutating func appendDeliveryBody(kind: HarnessDeliveryKind, text: String) {
      switch kind {
      case .childFailed, .notice: appendCode(text)
      case .human, .skill, .fromParent, .childDone, .childQuestion, .userAnswer: appendProse(text)
      }
    }

    mutating func appendDetailLine(_ text: HarnessDisplayText) {
      guard canAcceptBlock else {
        truncated = true
        return
      }
      blocks.append(.detailLine(text))
    }

    mutating func appendJoinedTitles<S: Sequence>(
      _ rawItems: S,
      key: L10nKey,
      separator: String = ", ",
      limit: Int = HarnessTextSanitizer.maxToolTitleLimit
    ) where S.Element == String {
      guard canAcceptBlock else {
        truncated = true
        return
      }
      var parts: [String] = []
      var accumulatedScalars = 0
      let separatorScalars = separator.unicodeScalars.count
      var scannedItems = 0
      let maxItems = max(limit * 2, 64)
      for raw in rawItems {
        if scannedItems >= maxItems { break }
        scannedItems += 1
        let itemBudget = min(
          HarnessTextSanitizer.defaultTitleLimit,
          max(1, limit - accumulatedScalars)
        )
        let safe = HarnessTextSanitizer.sanitizeTitle(raw, limit: itemBudget)
        if !parts.isEmpty {
          accumulatedScalars += separatorScalars
        }
        parts.append(safe)
        accumulatedScalars += safe.unicodeScalars.count
        if accumulatedScalars >= limit { break }
      }
      let joined = HarnessTextSanitizer.sanitizeTitle(
        parts.joined(separator: separator), limit: limit)
      blocks.append(.detailLine(.formatString(key, joined)))
    }

    mutating func appendSessionLink(sessionId: String, label: HarnessDisplayText) {
      guard canAcceptBlock else {
        truncated = true
        return
      }
      blocks.append(.sessionLink(sessionId: sessionId, label: label))
    }

    mutating func appendDiff(
      path: String,
      oldText: String?,
      newText: String,
      allowsEditorInspect: Bool,
      diffResult: (String?, String) -> HarnessDiffResult
    ) -> HarnessDiffResult? {
      guard canAcceptBlock else {
        truncated = true
        return nil
      }
      let result = diffResult(oldText, newText)
      blocks.append(.diff(path: path, result: result, allowsEditorInspect: allowsEditorInspect))
      return result
    }

    func build() -> [HarnessStreamLogItem.BodyBlock] {
      guard truncated else { return blocks }
      return blocks + [.detailLine(.key(.harnessLogBodyTruncated))]
    }

    private mutating func appendText(_ raw: String, isCode: Bool) {
      guard !raw.isEmpty else { return }
      guard canAcceptText else {
        isTextExhausted = true
        truncated = true
        return
      }
      let result = HarnessTextSanitizer.sanitizeOutputResult(
        raw,
        maxBytes: remainingTextBytes,
        maxLines: remainingTextLines,
        maxScanned: remainingScanScalars
      )
      commitTextResult(result, isCode: isCode)
    }

    private mutating func commitTextResult(
      _ result: HarnessTextSanitizer.BoundedOutputResult,
      isCode: Bool
    ) {
      usedScannedScalars += result.scanned
      if result.truncated {
        truncated = true
        isTextExhausted = true
      } else if usedScannedScalars >= HarnessStreamEntryMapper.maxBodyScanScalars {
        isTextExhausted = true
      }
      guard !result.text.isEmpty else { return }
      usedTextBytes += result.bytes
      usedTextLines += result.lines
      blocks.append(isCode ? .code(result.text) : .prose(result.text))
    }
  }
}
