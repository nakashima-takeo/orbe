import CoreGraphics
import Foundation

/// エディター面の左の列の幅・開閉と、PR のパネルの変更ファイルをツリーで見せるか。アプリ全体で 1 つ（タブ・workspace を
/// またいで同じ）で、app-state に永続する。左の列の中身は連の画面で決まり、ここは持たない。幅の範囲（下限と上限）はここで
/// 守り、面の大きさで決まる限界（本体に最低幅が残る）は、大きさを知る pane が決める。
@MainActor @Observable
final class EditorSidebarState {
  private(set) var width: CGFloat
  private(set) var isOpen: Bool
  /// PR のパネルの変更ファイルをツリーで見せる（偽ならリスト）。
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

  /// app-state から復元する（以後の変更は書き戻す）。読めない幅は既定、範囲外の幅は近い方の端、開閉の欠落は開、ツリーか
  /// リストかの欠落はツリー。
  static func loaded() -> EditorSidebarState {
    let record = AppStatePersistence.load()?.editorSidebar
    let width = record?.width.map { CGFloat($0) }
    return EditorSidebarState(
      width: width ?? Theme.Layout.editorSidebar,
      isOpen: record?.isOpen ?? true,
      pullRequestFilesAsTree: record?.pullRequestFilesAsTree ?? true, persists: true)
  }

  /// ドラッグ中の幅（範囲に収める。書き戻しは `commit`）。
  func setWidth(_ width: CGFloat) {
    let clamped = Self.clamp(width)
    guard clamped != self.width else { return }
    self.width = clamped
  }

  /// 幅を標準の幅に戻す（書き戻す）。
  func resetWidth() {
    setWidth(Theme.Layout.editorSidebar)
    save()
  }

  /// ドラッグの終わり。幅を書き戻す。
  func commit() { save() }

  /// 開く・閉じる（書き戻す）。
  func setOpen(_ open: Bool) {
    guard open != isOpen else { return }
    isOpen = open
    save()
  }

  /// PR のパネルの変更ファイルをツリーかリストで見せる（書き戻す）。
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
