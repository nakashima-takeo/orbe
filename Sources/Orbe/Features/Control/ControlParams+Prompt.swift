import Foundation

extension ControlParams {
  private static let maxPromptBytes = 128 << 10

  func checkPrompt(_ key: String, _ text: String) throws(ControlError) {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw invalid(key, "must not be blank")
    }
    guard text.utf8.count <= Self.maxPromptBytes else {
      throw invalid(key, "must be at most \(Self.maxPromptBytes) bytes")
    }
  }
}
