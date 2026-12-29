import Foundation

enum EditorUnderlayKind: Equatable {
  case terminal
  case harness
}

@MainActor @Observable
final class EditorShellModel {
  enum Panel {
    case files
    case search
    case sourceControl
    case pullRequest

    init(screen: EditorScreen, files: Panel) {
      switch screen {
      case .files: self = files
      case .changes: self = .sourceControl
      case .pullRequest: self = .pullRequest
      }
    }

    var screen: EditorScreen {
      switch self {
      case .files, .search: .files
      case .sourceControl: .changes
      case .pullRequest: .pullRequest
      }
    }
  }

  enum CurrentItem: Equatable {
    case file(CurrentFile)
    case diff(DiffFileHeader.Subject)
    case list(DiffListID)
  }

  struct CurrentFile: Equatable {
    let directory: String
    let name: String
    let isPreview: Bool
    let mark: EditorItemListRow.Mark
    var action: FileAction?
    let showsKeepOpenKey: Bool
  }

  enum FileAction: Equatable {
    case show(DocumentForm)
    case openInBrowser(saves: Bool)
  }

  var panel = Panel.files
  var isPeeking = false
  var underlayKind = EditorUnderlayKind.terminal
  var bodyBandHeight: CGFloat = 0
  var currentItem: CurrentItem?
  var canOpenItemList = false

  @ObservationIgnored var open: (URL, EditorSession.OpenMode) -> Void = { _, _ in }
  @ObservationIgnored var createFile: () -> Void = {}
  @ObservationIgnored var createDirectory: () -> Void = {}
  @ObservationIgnored var collapseAll: () -> Void = {}
  @ObservationIgnored var closeDocument: (URL, CGRect) -> Void = { _, _ in }
  @ObservationIgnored var focusBody: () -> Void = {}
  @ObservationIgnored var selectScreen: (EditorScreen) -> Void = { _ in }
  @ObservationIgnored var toggleSidebar: () -> Void = {}
  @ObservationIgnored var toggleItemList: () -> Void = {}
  @ObservationIgnored var keepOpen: () -> Void = {}
  @ObservationIgnored var performFileAction: (FileAction) -> Void = { _ in }
  @ObservationIgnored var itemButtonFrameDidChange: (CGRect) -> Void = { _ in }
  @ObservationIgnored var barChipFrameDidChange: (EditorScreen, CGRect?) -> Void = { _, _ in }
  @ObservationIgnored var updateExplorerLayout: ((inout ExplorerLayout) -> Void) -> Void = { _ in }
  @ObservationIgnored var actionButtonFrameDidChange: (UUID, CGRect?) -> Void = { _, _ in }
  @ObservationIgnored var inlineInputLostFocus: (Int) -> Void = { _ in }
  @ObservationIgnored var inlineInputMayTakeFocus: () -> Bool = { true }
}
