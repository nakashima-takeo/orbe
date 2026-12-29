import CoreGraphics
import Foundation

@MainActor @Observable
final class EditorSidebarState {
  private(set) var width: CGFloat
  private(set) var isOpen: Bool
  private(set) var pullRequestFilesAsTree: Bool
  @ObservationIgnored private let persists: Bool

  init(
    width: CGFloat = Theme.Layout.editorSidebar, isOpen: Bool = true,
    pullRequestFilesAsTree: Bool = true, persists: Bool = false
  ) {
    self.width = Self.clamp(width)
    self.isOpen = isOpen
    self.pullRequestFilesAsTree = pullRequestFilesAsTree
    self.persists = persists
  }

  static func loaded() -> EditorSidebarState {
    let record = AppStatePersistence.load()?.editorSidebar
    let width = record?.width.map { CGFloat($0) }
    return EditorSidebarState(
      width: width ?? Theme.Layout.editorSidebar,
      isOpen: record?.isOpen ?? true,
      pullRequestFilesAsTree: record?.pullRequestFilesAsTree ?? true, persists: true)
  }

  func setWidth(_ width: CGFloat) {
    let clamped = Self.clamp(width)
    guard clamped != self.width else { return }
    self.width = clamped
  }

  func resetWidth() {
    setWidth(Theme.Layout.editorSidebar)
    save()
  }

  func commit() { save() }

  func setOpen(_ open: Bool) {
    guard open != isOpen else { return }
    isOpen = open
    save()
  }

  func setPullRequestFilesAsTree(_ asTree: Bool) {
    guard asTree != pullRequestFilesAsTree else { return }
    pullRequestFilesAsTree = asTree
    save()
  }

  private static func clamp(_ width: CGFloat) -> CGFloat {
    guard width.isFinite else { return Theme.Layout.editorSidebar }
    return min(
      max(Theme.Layout.editorSidebarMinWidth, width.rounded()), Theme.Layout.editorSidebarMaxWidth)
  }

  private func save() {
    guard persists else { return }
    let record = EditorSidebarRecord(
      width: Double(width), isOpen: isOpen, pullRequestFilesAsTree: pullRequestFilesAsTree)
    AppStatePersistence.update { $0.editorSidebar = record }
  }
}
