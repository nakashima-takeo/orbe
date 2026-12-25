import Foundation

public enum Occurrences {
  public static let limit = 999
  public static let maxSelectionLength = 200

  public static func selectionOccurrences(
    of question: SearchQuestion, selections: [NSRange], in text: TextRope, findNeedle: String?,
    findFieldFocused: Bool, window: Int = TextSearch.scanWindow
  ) -> [NSRange] {
    let needle = question.needle
    guard !needle.isEmpty, (needle as NSString).length <= maxSelectionLength,
      !needle.contains(where: \.isNewline), !needle.allSatisfy({ $0 == " " || $0 == "\t" })
    else { return [] }
    if let findNeedle, !findNeedle.isEmpty {
      if findFieldFocused { return [] }
      if question.rule == .find, findNeedle.lowercased() == needle.lowercased() { return [] }
    }
    let matches = TextSearch.matches(
      of: needle, in: text, rule: question.rule, limit: limit, window: window)
    let sorted = selections.sorted {
      $0.location != $1.location ? $0.location < $1.location : $0.length < $1.length
    }
    var result: [NSRange] = []
    var j = 0
    for match in matches {
      while j < sorted.count, precedes(sorted[j], match) { j += 1 }
      if j < sorted.count {
        let selection = sorted[j]
        if selection == match { continue }
        if selection.length > 0, NSIntersectionRange(match, selection).length > 0 { continue }
      }
      result.append(match)
    }
    return result
  }

  private static func precedes(_ a: NSRange, _ b: NSRange) -> Bool {
    a.location != b.location ? a.location < b.location : NSMaxRange(a) < NSMaxRange(b)
  }

  public static let maxLineLength = 1000

  public static func wordWindow(caret: Int, line: NSRange) -> NSRange {
    guard line.length > maxLineLength else { return line }
    let column = caret + 1
    let start = max(line.location, column - maxLineLength / 2)
    let end = min(NSMaxRange(line), column + maxLineLength / 2)
    return NSRange(location: start, length: max(0, end - start))
  }

  public static func word(at selection: NSRange, text: String, textStart: Int) -> NSRange? {
    let length = (text as NSString).length
    let position = selection.location - textStart
    guard position >= 0, position <= length, NSMaxRange(selection) - textStart <= length else {
      return nil
    }
    var found: NSRange?
    func visit(
      _ match: NSTextCheckingResult?, _: NSRegularExpression.MatchingFlags,
      _ stop: UnsafeMutablePointer<ObjCBool>
    ) {
      guard let range = match?.range, range.location <= position else {
        stop.pointee = true
        return
      }
      guard NSMaxRange(range) >= position else { return }
      stop.pointee = true
      guard NSMaxRange(range) >= NSMaxRange(selection) - textStart else { return }
      found = NSRange(location: textStart + range.location, length: range.length)
    }
    wordPattern.enumerateMatches(
      in: text, range: NSRange(location: 0, length: length), using: visit)
    return found
  }

  public static func wordOccurrences(
    of word: NSRange, in text: TextRope, window: Int = TextSearch.scanWindow
  ) -> [NSRange] {
    guard word.length > 0, NSMaxRange(word) <= text.length else { return [] }
    return TextSearch.matches(
      of: text.substring(word), in: text, rule: .word, limit: limit, window: window)
  }

  private static let wordPattern: NSRegularExpression = {
    let escaped = WordSeparators.characters.map { "\\\($0)" }.joined()
    // swiftlint:disable:next force_try
    return try! NSRegularExpression(
      pattern: "(-?[0-9]*\\.[0-9][A-Za-z0-9_]*)|([^\(escaped)\\s]+)")
  }()
}
