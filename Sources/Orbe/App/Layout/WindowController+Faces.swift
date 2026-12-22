import AppKit

/// エディターの開閉——見せているものの導出と、開閉の命令（⌘E・⌘⇧F、タブをエディターで見せる操作。制御 API の
/// `open_file`・`open_diff` も通る）、⌥ だけの長押しの間の透かし。
extension WindowController {
  /// 前面の workspace で見せているもの。選択と `editorShownTab` と ⌥ だけの長押しが成立しているかから導く。焦点の行き先・
  /// 上段の現在地・見ているタブ・content の照合がこれを読む。
  enum Presentation {
    case empty
    case board
    case tab(WorkspaceTab)
    case editor(WorkspaceTab)
    /// エディターで見せているタブを、⌥ だけを押している間、タブ面で見せている（透かし）。焦点と現在地はエディターのまま。
    case peek(WorkspaceTab)
  }

  var presentation: Presentation {
    switch current.selection {
    case .empty: .empty
    case .board: .board
    case .tab(let tab):
      if tab !== editorShownTab {
        .tab(tab)
      } else if optionHold.isHolding {
        .peek(tab)
      } else {
        .editor(tab)
      }
    }
  }

  /// `group` の器の見せ方。見せているものがその連のタブのエディターか透かしならそれ、ほかはタブ面。
  func facesMode(of group: TabGroup) -> GroupFacesView.Mode {
    switch presentation {
    case .editor(let tab) where tab.group === group: .editor
    case .peek(let tab) where tab.group === group: .peek
    default: .tab
    }
  }

  /// chrome の現在地。タブ面で見せているタブは cwd、エディターで見せているタブ（透かしを含む）はその連が導く値。
  var chromeLocation: WorkspaceTab.Location? {
    switch presentation {
    case .tab(let tab): .cwd(tab.cwd)
    case .editor(let tab), .peek(let tab): tab.group.editorLocation
    case .board, .empty: nil
    }
  }

  /// 「見ているタブ」＝ウィンドウがキー（前面）のときに、アクティブ workspace でタブ面が見えているタブ。
  var visibleTab: WorkspaceTab? {
    guard window.isKeyWindow else { return nil }
    switch presentation {
    case .tab(let tab), .peek(let tab): return tab
    case .editor, .board, .empty: return nil
    }
  }

  /// 完了通知の消費：見ているタブの done を消費して done バッジを消す。
  /// 背面・背景タブの done は残す。描画（`renderSelection`）・done 到着・前面復帰・透かしの出入りが共有する。
  func consumeVisibleTabDone() { visibleTab?.consumeDoneState() }

  /// ⌥ だけの長押しが成立を許すか: 前面の窓で、オーバーレイ（パレット・ヘルプなど）が出ておらず、エディターを開いている。
  var allowsPeek: Bool {
    guard window.isKeyWindow, model.overlay == .none else { return false }
    if case .editor = presentation { return true }
    return false
  }

  /// ⌥ だけの長押しが成立した・終わった。選んでいるタブの連の器へ見せ方を動きつきで写し、タブ面が露出したなら done を
  /// 消費する。`renderSelection` は通さない（フォーカスを当て直さない）。
  func optionHoldDidChange() {
    switch presentation {
    case .editor(let tab), .peek(let tab):
      tab.group.view.show(facesMode(of: tab.group), animated: true)
      consumeVisibleTabDone()
    case .tab, .board, .empty: break
    }
  }

  /// ⌘E。選んでいるタブのエディターを開く・閉じる（動きつき）。選んでいるタブが無ければ（ボード・空）、⌘T が新しいタブを
  /// 入れる連（root の連）から休眠ハーネスタブ以外の左端のタブ（端末タブまたは既に活性化済みのハーネスタブ）を選んで
  /// エディターで見せる。root の連が無いか休眠ハーネスタブのみなら、休眠ハーネスタブを起こさず ⌘T と同じ規則で新しい
  /// シェルのタブを起こし、選んでエディターで見せる。エディターは連が持つので、使える既存タブがあるのに新しいタブを足しても、
  /// 使わないシェルのタブが増えるだけになる。
  func toggleEditorFace() {
    guard let tab = activeTab else {
      let key = GitWorktreeRoot.root(of: store.baseDirectory(inWorkspaceAt: activeWorkspace))
      if let lead = current.tabs.first(where: {
        $0.groupKey == key && ($0.isTerminal || $0.activated)
      }) {
        showInEditor(lead)
      } else {
        openTab(workspaceIndex: activeWorkspace, cwd: nil, selection: .editor)
      }
      return
    }
    editorShownTab = editorShownTab === tab ? nil : tab
    renderSelection(animated: true)
  }

  /// `tab` を選んでエディターで見せる（別の workspace のタブなら、その workspace へ移る）。既に見せていれば何もしない。
  /// 前から選んでいたタブなら開く動きを付け、別のタブへ移るなら即時。
  func showInEditor(_ tab: WorkspaceTab) {
    guard editorShownTab !== tab, let index = store.workspaceIndex(of: tab) else {
      return
    }
    select(.tab(tab), inWorkspaceAt: index, inEditor: true)
  }

  /// エディターで見せているタブの端末の入力の行に、参照 `reference` を入れる。エディターを閉じて端末に焦点を移す。
  /// 参照は貼り付けとして入れるので、実行はしない。端末のタブでなければ警告音を鳴らして何もしない。
  func enterReference(_ reference: FileReference) {
    guard let tab = editorShownTab, let terminal = tab.terminalBody else {
      NSSound.beep()
      return
    }
    select(.tab(tab))
    terminal.surface.pasteText(reference.terminalInput(from: terminal.cwd))
  }

  /// ⌘⇧F。選んでいるタブをエディターで見せ、Files の画面で左の列を検索パネルにして開き、入力欄に焦点を入れる。種は押した時点の焦点で
  /// 決めるので、エディターを開く前に取る。選んでいるタブが無ければ no-op。
  func findInProject() {
    guard let tab = activeTab else { return }
    let pane = tab.group.view.editor
    let seed = pane.projectSearchSeed()
    showInEditor(tab)
    pane.showProjectSearch(seed: seed)
  }
}
