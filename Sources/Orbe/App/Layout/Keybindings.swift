import AppKit

/// Orbe（chrome）が先取りするキー操作。surface へは転送しない。
/// mac 慣習ベースのキュレート既定の単一ソース。
enum ChromeAction {
  case increaseFontSize  // 文字を大きくする（端末は端末の文字・ハーネスは会話と入力欄）
  case decreaseFontSize  // 文字を小さくする（対象は increaseFontSize と同じ）
  case resetFontSize  // 文字を標準の大きさに戻す（対象は increaseFontSize と同じ）
  case closeTab
  case showClosedAgentsPalette  // 閉じたエージェント パレットを開く
  case nextTab
  case prevTab
  case find  // 検索（端末はスクロールバック・エディターはファイル内）
  case findInProject  // プロジェクト全体を検索（エディターの検索パネル）
  case switchWorkspace  // workspace コマンドパレットを開く
  case launchDefaultAgent  // デフォルトエージェントを新タブで起動
  case showAgentPalette  // エージェント起動パレットを開く
  case showWorktreePalette  // worktree パレット（worktree・ブランチを選んで新しいタブを開く）を開く
  case newTab  // 基点（選んでいるタブの cwd、無ければ workspace の root）に shell の新しいタブを開く
  case openEditor  // 基点（選んでいるタブの cwd、無ければ workspace の root）を GUI エディタで開く
  case rename  // フォーカス中タブをリネーム
  case showSettings  // 設定パレットを開く
  case scrollToTop  // 先頭へジャンプ（端末はスクロールバック・エディターは文書・ハーネスは会話）
  case scrollToBottom  // 末尾へジャンプ（対象は scrollToTop と同じ）
  case toggleHelp  // ヘルプオーバーレイ（ショートカットチートシート）をトグル開閉
  case toggleEditorFace  // エディターを開く・閉じる。選んでいるタブが無ければ shell の新しいタブを開いてエディターで見せる
  case saveDocument  // エディター焦点の文書を保存
  case toggleEditorSidebar  // エディターの左の列（ツリー）を開く・閉じる
  case toggleEditorItemList  // エディターの上のバーの今の項目の一覧を開く・閉じる
  case toggleWindowPin  // 主窓を最前面に固定する・固定を解く
}

/// 面（surface・エディター pane・ハーネスのホスト面）から届く、ウィンドウレベルの chrome 操作（タブ・workspace）。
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

/// 焦点の面がそれぞれの意味で扱う（または無効として消費・素通しする）面ローカル操作。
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

/// `ChromeAction` の排他分類。
enum ChromeActionScope: Equatable {
  case window(WindowCommand)
  case faceLocal(FaceLocalChromeAction)
}

extension ChromeAction {
  /// ウィンドウ共通と面ローカルの分類。各面のキー経路と window レベル経路（`ChromeHostingView`）が共有する。
  /// 網羅 switch（default 無し）＝新ケース追加時に分類をコンパイルで求める。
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

  /// WindowController へ届く window コマンド。面ローカル操作は nil。
  var windowCommand: WindowCommand? {
    if case .window(let command) = scope { return command }
    return nil
  }

  /// キーを所有する面（端末・エディター・ハーネスの 3 面）。window コマンドは面を問わず上位へ届く。
  /// エディター専用キーは端末では端末へ素通しし、ハーネスでは消費する。各面共通のキーは焦点の面が
  /// それぞれの意味で扱い、意味を持たない面では何も起こさず消費する。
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
  /// タブが無くても意味を持ち安全に実行できる window コマンドか。
  /// true のものだけを window レベル（`ChromeHostingView.performKeyEquivalent`）で0タブでも配信する。
  /// 網羅 switch（default 無し）＝新ケース追加時に分類漏れをコンパイルエラーで検出する。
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
    // 対象は Cmd（＋Shift）のみ。Opt/Ctrl 併用は surface 側へ素通しする。
    let flags = event.modifierFlags
    guard flags.contains(.command), flags.isDisjoint(with: [.option, .control]) else { return nil }
    // 矢印は Shift 有無で文字が変わらず文字 switch で次/前を分けられないため specialKey で判定。
    // Shift 必須にして Cmd+←/→（行頭・行末移動）は surface へ通す。
    if flags.contains(.shift) {
      switch event.specialKey {
      case .rightArrow: return .nextTab  // Cmd+Shift+→
      case .leftArrow: return .prevTab  // Cmd+Shift+←
      default: break
      }
    } else {
      switch event.specialKey {
      case .upArrow: return .scrollToTop  // Cmd+↑
      case .downArrow: return .scrollToBottom  // Cmd+↓
      default: break
      }
    }
    switch event.charactersIgnoringModifiers {
    case "=", "+": return .increaseFontSize
    case "-": return .decreaseFontSize
    case "0": return .resetFontSize
    case ",": return .showSettings  // Cmd+,
    case "e": return .toggleEditorFace  // Cmd+E
    case "f": return .find  // Cmd+F
    case "F": return .findInProject  // Cmd+Shift+F
    case "r": return .rename  // Cmd+R
    case "s": return .saveDocument  // Cmd+S
    case "b": return .toggleEditorSidebar  // Cmd+B
    case "p": return .toggleEditorItemList  // Cmd+P
    case "P": return .toggleWindowPin  // Cmd+Shift+P
    case "w": return .closeTab  // Cmd+W
    case "t": return .newTab  // Cmd+T
    case "T": return .showClosedAgentsPalette  // Cmd+Shift+T
    case "}": return .nextTab  // Cmd+Shift+]
    case "{": return .prevTab  // Cmd+Shift+[
    case "S": return .switchWorkspace  // Cmd+Shift+S
    case "A": return .showAgentPalette  // Cmd+Shift+A
    case "C": return .launchDefaultAgent  // Cmd+Shift+C
    case "E": return .openEditor  // Cmd+Shift+E
    case "X": return .showWorktreePalette  // Cmd+Shift+X
    case "h": return .toggleHelp  // Cmd+H（macOS Hide から奪取。メニューの Hide は無割当で残す）
    default: return nil
    }
  }
}
