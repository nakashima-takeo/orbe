import Foundation

extension HarnessUserQuestion {
  private static let maxDisplayedBytes = 8 * 1024
  private static let maxDisplayedLines = 100

  var displayedQuestion: HarnessTextSanitizer.BoundedOutputResult {
    HarnessTextSanitizer.sanitizeOutputResult(
      question, maxBytes: Self.maxDisplayedBytes, maxLines: Self.maxDisplayedLines)
  }
}
