public enum SyntaxRole: Int, CaseIterable, Hashable, Sendable {
  case keyword
  case keywordControl
  case type
  case function
  case string
  case comment
  case variable
  case punctuation
}
