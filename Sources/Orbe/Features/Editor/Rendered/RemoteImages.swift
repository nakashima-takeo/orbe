import OrbeEditorCore

@MainActor
final class RemoteImages {
  private(set) var allowed: [String: Int] = [:]
  private(set) var openedText: TextRope?
  private var isOpened = false

  func countAsOpened(with text: TextRope) -> Bool {
    guard !isOpened else { return false }
    isOpened = true
    openedText = text
    return true
  }

  func didReadOpenedText(_ images: [String: Int]) {
    allow(images)
    openedText = nil
  }

  func allow(_ images: [String: Int]) {
    allowed.merge(images, uniquingKeysWith: max)
  }
}
