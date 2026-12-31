import Foundation

extension HarnessUserQuestion {
  func answerText(optionIndices: Set<Int>, freeText: String?) -> String? {
    var parts = options.indices.filter(optionIndices.contains).map { options[$0].label }
    if let text = freeText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
      parts.append(text)
    }
    guard multiSelect ? !parts.isEmpty : parts.count == 1 else { return nil }
    return parts.joined(separator: ", ")
  }
}
