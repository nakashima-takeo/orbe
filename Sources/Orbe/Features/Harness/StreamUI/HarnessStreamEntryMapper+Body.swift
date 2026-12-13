import Foundation

/// 展開ログボディの件数・バイト数・行数上限と出力無害化を一元適用するビルダ。
extension HarnessStreamEntryMapper {
  struct BodyBuilder {
    private var blocks: [HarnessStreamLogItem.BodyBlock] = []
    private var usedTextBytes = 0
    private var usedTextLines = 0
    private var truncated = false

    mutating func appendProse(_ raw: String) {
      appendText(raw, isCode: false)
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
      guard blocks.count < HarnessStreamEntryMapper.maxBodyBlocks else {
        truncated = true
        return
      }
      blocks.append(.detailLine(text))
    }

    mutating func appendSessionLink(sessionId: String, label: HarnessDisplayText) {
      guard blocks.count < HarnessStreamEntryMapper.maxBodyBlocks else {
        truncated = true
        return
      }
      blocks.append(.sessionLink(sessionId: sessionId, label: label))
    }

    mutating func appendDiff(
      path: String,
      oldText: String?,
      newText: String,
      diffResult: (String?, String) -> HarnessDiffResult
    ) -> HarnessDiffResult? {
      guard blocks.count < HarnessStreamEntryMapper.maxBodyBlocks else {
        truncated = true
        return nil
      }
      let result = diffResult(oldText, newText)
      blocks.append(.diff(path: path, result: result))
      return result
    }

    func build() -> [HarnessStreamLogItem.BodyBlock] {
      guard truncated else { return blocks }
      return blocks + [.detailLine(.key(.harnessLogBodyTruncated))]
    }

    private mutating func appendText(_ raw: String, isCode: Bool) {
      guard !raw.isEmpty else { return }
      guard blocks.count < HarnessStreamEntryMapper.maxBodyBlocks,
        usedTextBytes < HarnessStreamEntryMapper.maxBodyTextBytes,
        usedTextLines < HarnessStreamEntryMapper.maxBodyTextLines
      else {
        truncated = true
        return
      }
      let result = HarnessTextSanitizer.sanitizeOutputResult(
        raw,
        maxBytes: HarnessStreamEntryMapper.maxBodyTextBytes - usedTextBytes,
        maxLines: HarnessStreamEntryMapper.maxBodyTextLines - usedTextLines
      )
      if result.truncated { truncated = true }
      guard !result.text.isEmpty else { return }
      usedTextBytes += result.bytes
      usedTextLines += result.lines
      blocks.append(isCode ? .code(result.text) : .prose(result.text))
    }
  }
}
