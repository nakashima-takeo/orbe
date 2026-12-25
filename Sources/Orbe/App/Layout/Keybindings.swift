import AppKit

enum ChromeAction {
  case increaseFontSize
  case decreaseFontSize
  case resetFontSize
  case closeTab
  case showClosedAgentsPalette
  case nextTab
  case prevTab
  case find
  case findInProject
  case switchWorkspace
  case launchDefaultAgent
  case showAgentPalette
  case showWorktreePalette
  case newTab
  case openEditor
  case rename
  case showSettings
  case scrollToTop
  case scrollToBottom
  case toggleHelp
  case toggleEditorFace
  case saveDocument
  case toggleEditorSidebar
  case toggleEditorItemList
  case toggleWindowPin
}

enum WindowCommand {
  case closeTab
  case showClosedAgentsPalette
  case nextTab
  case prevTab
  case switchWorkspace
  case launchDefaultAgent
  case showAgentPalette
  case showWorktreePalette
  case newTab
  case openEditor
  case renameTab
  case showSettings
  case toggleHelp
  case toggleEditorFace
  case findInProject
  case toggleWindowPin
}

enum FaceLocalChromeAction: Equatable {
  case increaseFontSize
  case decreaseFontSize
  case resetFontSize
  case find
  case scrollToTop
  case scrollToBottom
  case saveDocument
  case toggleEditorSidebar
  case toggleEditorItemList
}

enum ChromeActionScope: Equatable {
  case window(WindowCommand)
  case faceLocal(FaceLocalChromeAction)
}

extension ChromeAction {
  var scope: ChromeActionScope {
    switch self {
    case .closeTab: return .window(.closeTab)
    case .showClosedAgentsPalette: return .window(.showClosedAgentsPalette)
    case .nextTab: return .window(.nextTab)
    case .prevTab: return .window(.prevTab)
    case .switchWorkspace: return .window(.switchWorkspace)
    case .launchDefaultAgent: return .window(.launchDefaultAgent)
    case .showAgentPalette: return .window(.showAgentPalette)
    case .showWorktreePalette: return .window(.showWorktreePalette)
    case .newTab: return .window(.newTab)
    case .openEditor: return .window(.openEditor)
    case .rename: return .window(.renameTab)
    case .showSettings: return .window(.showSettings)
    case .toggleHelp: return .window(.toggleHelp)
    case .toggleEditorFace: return .window(.toggleEditorFace)
    case .findInProject: return .window(.findInProject)
    case .toggleWindowPin: return .window(.toggleWindowPin)
    case .increaseFontSize: return .faceLocal(.increaseFontSize)
    case .decreaseFontSize: return .faceLocal(.decreaseFontSize)
    case .resetFontSize: return .faceLocal(.resetFontSize)
    case .find: return .faceLocal(.find)
    case .scrollToTop: return .faceLocal(.scrollToTop)
    case .scrollToBottom: return .faceLocal(.scrollToBottom)
    case .saveDocument: return .faceLocal(.saveDocument)
    case .toggleEditorSidebar: return .faceLocal(.toggleEditorSidebar)
    case .toggleEditorItemList: return .faceLocal(.toggleEditorItemList)
    }
  }

  var windowCommand: WindowCommand? {
    if case .window(let command) = scope { return command }
    return nil
  }

  enum Owner {
    case window
    case editor
    case eachFace
  }

  var owner: Owner {
    switch scope {
    case .window:
      return .window
    case .faceLocal(let local):
      switch local {
      case .saveDocument, .toggleEditorSidebar, .toggleEditorItemList:
        return .editor
      case .increaseFontSize, .decreaseFontSize, .resetFontSize, .find, .scrollToTop,
        .scrollToBottom:
        return .eachFace
      }
    }
  }
}

extension WindowCommand {
  var availableWithoutTabs: Bool {
    switch self {
    case .showClosedAgentsPalette, .switchWorkspace,
      .launchDefaultAgent, .showAgentPalette, .showWorktreePalette, .newTab, .openEditor,
      .showSettings, .toggleHelp, .toggleEditorFace, .toggleWindowPin:
      return true
    case .nextTab, .prevTab, .renameTab, .closeTab, .findInProject:
      return false
    }
  }
}

enum Keybindings {
  static func chromeAction(for event: NSEvent) -> ChromeAction? {
    let flags = event.modifierFlags
    guard flags.contains(.command), flags.isDisjoint(with: [.option, .control]) else { return nil }
    if flags.contains(.shift) {
      switch event.specialKey {
      case .rightArrow: return .nextTab
      case .leftArrow: return .prevTab
      default: break
      }
    } else {
      switch event.specialKey {
      case .upArrow: return .scrollToTop
      case .downArrow: return .scrollToBottom
      default: break
      }
    }
    switch event.charactersIgnoringModifiers {
    case "=", "+": return .increaseFontSize
    case "-": return .decreaseFontSize
    case "0": return .resetFontSize
    case ",": return .showSettings
    case "e": return .toggleEditorFace
    case "f": return .find
    case "F": return .findInProject
    case "r": return .rename
    case "s": return .saveDocument
    case "b": return .toggleEditorSidebar
    case "p": return .toggleEditorItemList
    case "P": return .toggleWindowPin
    case "w": return .closeTab
    case "t": return .newTab
    case "T": return .showClosedAgentsPalette
    case "}": return .nextTab
    case "{": return .prevTab
    case "S": return .switchWorkspace
    case "A": return .showAgentPalette
    case "C": return .launchDefaultAgent
    case "E": return .openEditor
    case "X": return .showWorktreePalette
    case "h": return .toggleHelp
    default: return nil
    }
  }
}
