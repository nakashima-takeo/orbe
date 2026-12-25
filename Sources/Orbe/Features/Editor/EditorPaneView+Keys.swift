import AppKit
import OrbeEditorCore

/// 焦点とキー。焦点の行き先は本体の並び（文書の並び・差分の面の並び）、面が無ければ pane 自身。
/// chrome キーは first responder が自分か配下のときだけ先取りする。
extension EditorPaneView {
  /// first responder が自分か配下にあるか。
  var focusIsInside: Bool {
    guard let responder = window?.firstResponder as? NSView else { return false }
    return responder === self || responder.isDescendant(of: self)
  }

  /// フォーカスが本体にあるか——面の中にあって、左の列にも一覧の器にも置き場にも面の中の確認にも無い。本体の面を置き換える
  /// とき、フォーカスが本体にある場合だけ、新しい行き先へフォーカスを移す。
  var focusIsInBody: Bool {
    focusIsInside && !focusIsInSidebar && !focusIsInItemList && !focusIsInDock && !focusIsInConfirm
  }

  /// 焦点の行き先。文書の本体なら文書の並びか整形表示の面、差分の本体なら差分の面の並び（キーはその行き先の面が受ける）、面が
  /// 無ければ（PR の案内・空と、整形表示の面をまだ借りていない間を含む）自分。
  var focusTarget: NSView {
    switch body {
    case .document(let shown): shown.responder
    case .rendered(let shown): shown.isShown ? shown.view.responder : self
    case .diff(let list): list.stack.responder
    case .pullRequestNotice, .empty: self
    }
  }

  override var acceptsFirstResponder: Bool { true }

  /// 焦点を明け渡した。一覧のための預かりはここで終わる。行内入力を預かっていたなら、入力欄が失ったときと同じ判定へ
  /// 通す（戻った行の入力欄なら残り、面の外なら取り消し）。
  override func resignFirstResponder() -> Bool {
    endListFocusHold()
    if let generation = tree.input?.generation { inlineInputLostFocus(generation: generation) }
    return super.resignFirstResponder()
  }

  /// 空の器の中身は静止しているので、本体のどこを押しても面自身が受ける（焦点を取る）。骨の host と PR の案内の host
  /// は自分で受ける（PR の案内は、ボタンの外の押下で面が焦点を取る）。
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    guard !faceHost.isHidden, let hit, hit.isDescendant(of: faceHost) else { return hit }
    return self
  }

  override func mouseDown(with event: NSEvent) {
    focusEditor()
  }

  /// chrome キーの解決点。first responder が自分か配下のときだけ効く——隠れた連の pane も窓に残るので、
  /// 焦点が自分か配下に無いときは素通しする。エディターのキーは ⌘S（保存）・⌘B（左の列の開閉）・⌘P（上のバーの今の項目の
  /// ボタンを押すのと同じ。ボタンが出ていなければ何もしない）。面の中の確認にフォーカスがある間は、窓のキーだけを上位へ渡し、
  /// ほかの chrome キーは何もせずに消費する（→ `confirmKeyEquivalent`）。フォーカスが置き場の中にある間の ⌘ つきのキーは、まず
  /// ポップアップの中身へ渡す。検索パネル・ソース管理パネル・PR のパネルの中のキーは chrome キーより先に見る。
  /// chrome キーを走らせる前に焦点の文書の変換を確定する（⌘F の種の読み取りや焦点の移動の前に、変換の状態と IME の状態を
  /// 揃える。未確定の文字は既に本文にあるので、⌘S は見えている本文を保存する）。
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if focusIsInConfirm { return confirmKeyEquivalent(event) }
    if focusIsInDock, event.modifierFlags.contains(.command), popup.keyEquivalent(event) {
      return true
    }
    if focusIsInside,
      handleProjectSearchKey(event) || handleSourceControlKey(event)
        || handlePullRequestKey(event)
    {
      return true
    }
    guard focusIsInside, let action = Keybindings.chromeAction(for: event)
    else { return super.performKeyEquivalent(with: event) }
    document?.surface.commitMarkedText()
    diffList?.stack.keySurface?.commitMarkedText()
    switch action.owner {
    case .window:
      if let command = action.windowCommand { group?.requestWindowCommand(command) }
      return true
    case .editor:
      switch action {
      case .toggleEditorSidebar: toggleSidebar()
      case .toggleEditorItemList: toggleItemList()
      default: saveEdited()
      }
      return true
    case .eachFace:
      switch action {
      case .find:
        showSearch()
        return true
      case .increaseFontSize, .decreaseFontSize, .resetFontSize:
        return true
      default:
        return super.performKeyEquivalent(with: event)
      }
    }
  }

  /// 面の中の確認にフォーカスがある間の ⌘ つきのキー。窓のキー（タブの切り替え・⌘W など）は今までどおり連経由で上位へ
  /// 渡す——面が隠れれば確認はキャンセルで閉じ、ほかへフォーカスが移れば見張りが閉じる。エディターのキー（⌘S・⌘B・⌘P）と、
  /// 各面共通のキー（⌘F・⌘↑↓・⌘+ / ⌘- / ⌘0）は、幕の裏で働かないよう何もせずに消費する。chrome キーでないキーは扱わない
  /// （メニューへ。宛先は確認の host から辿るので、幕の裏の面には届かない）。
  private func confirmKeyEquivalent(_ event: NSEvent) -> Bool {
    guard let action = Keybindings.chromeAction(for: event) else { return false }
    if action.owner == .window, let command = action.windowCommand {
      group?.requestWindowCommand(command)
    }
    return true
  }

  /// 面の無い本体で通常の打鍵を飲む（面があれば打鍵はテキスト面に届き、ここへは来ない）。
  override func keyDown(with event: NSEvent) {}

  /// ⌘S。本体で編集している文書を保存し、保存できたら、その文書を渡して `next` を呼ぶ。ディスクが変わっていて失敗したら「上書き／キャンセル」を sheet で出し、上書きで
  /// force 保存する。force 保存するのは同意した文書——sheet の間もセッションは動く（エージェントの `open_file` が本体を
  /// 差し替える）ので、応答時点の本体ではなく出した時点の文書を束ね、まだ居ることを確かめてから書く
  /// （`requestClose` と同型）。それ以外の失敗は beep（`open` と同じ理由でエラー面は持たない）。
  func saveEdited(then next: @escaping (EditorDocument) -> Void = { _ in }) {
    guard let group, let target = group.editor.editedDocument else { return }
    do {
      try group.editor.saveEdited()
      next(target)
    } catch EditorDocumentError.diskChanged {
      guard let window else { return }
      let alert = UnsavedGate.overwriteAlert(language: localization.language)
      alert.beginSheetModal(for: window) { [weak self, weak target] response in
        guard let self, let group = self.group, let target,
          group.editor.holds(target),
          UnsavedGate.shouldOverwrite(response)
        else { return }
        do {
          try target.save(force: true)
          next(target)
        } catch {
          NSSound.beep()
          NSLog("%@", "[editor] forced save failed: \(error)")
        }
      }
    } catch {
      NSSound.beep()
      NSLog("%@", "[editor] save failed: \(error)")
    }
  }
}

extension EditorPaneView {
  /// 面の器（一覧の器・ポップアップの器・ポップアップの中のメニュー・面の中の確認）を閉じた。esc で閉じたなら、そのキーを
  /// 押し続けて届く esc のキーリピートを捨て始める（→ `keyRepeatIsSwallowed`）。
  func containerDidClose(_ dismissal: EditorDismissal) {
    if dismissal == .escape { swallowedRepeat = "\u{1b}" }
  }

  /// キー `characters` で焦点を移した後、そのキーを押し続けて届くキーリピートを、どこにも届けずに捨てる——esc で面の器を
  /// 閉じた後にフォーカスが戻った所（一覧・本文・欄）で、押し続けただけの esc が選択を外す・検索バーを閉じる・カーソルを 1 本に
  /// 戻す・ポップアップを閉じることのないように。キー c で開いた新しいコメントの欄に、押し続けただけの c が入らないように。
  /// キーリピートでない打鍵が届けば、捨てるのをやめる（次のそのキーは、移った所のふつうの打鍵）。捨てたら true。
  func keyRepeatIsSwallowed(_ event: NSEvent) -> Bool {
    guard let swallowedRepeat else { return false }
    guard event.isARepeat, event.charactersIgnoringModifiers == swallowedRepeat else {
      if !event.isARepeat { self.swallowedRepeat = nil }
      return false
    }
    return true
  }
}

extension EditorPaneView {
  /// フォーカスの受け手が字を打つ場か——入力コンテキストを持つ（入力欄・コミットメッセージ欄・編集できるテキスト面・
  /// テキスト面の中の返信欄）。一覧・読むだけのテキスト面・面自身は持たない。
  var focusTakesTyping: Bool {
    (window?.firstResponder as? NSView)?.inputContext != nil
  }

  /// 循環のキー（Tab・⇧Tab・⌃Tab・⌃⇧Tab）: 画面を Changes → PR → Files の順（⇧ つきは逆順）に切り替える（上のバーで
  /// 選ぶのと同じ経路）。イベントの監視（`updateEventMonitor`）が、面の中の確認が出ていない間に呼ぶ。素通しするのは、
  /// フォーカスが面の外にあるとき・受け手が変換中のとき（キーは日本語入力へ）・⌃ が無く、かつ受け手が字を打つ場で、かつ
  /// 循環の途中でないとき（Tab は受け手の入力）。循環の途中は字を打つ場でも切り替える——Tab で Files に着くとフォーカスは
  /// 本文に入るので、続けて押した Tab で本文を字下げしない。切り替えたら循環の途中にし、そのキーを押し続けて届くキーリピートを
  /// 捨て始める（→ `keyRepeatIsSwallowed`）。扱ったら true。
  func handleCycleKey(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard focusIsInside, event.specialKey == .tab || event.specialKey == .backTab,
      flags.isSubset(of: [.control, .shift]),
      (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
      flags.contains(.control) || isCyclingScreens || !focusTakesTyping,
      let screen = group?.editor.screen
    else { return false }
    switchScreen(screen.neighbor(forward: !flags.contains(.shift)))
    isCyclingScreens = true
    swallowedRepeat = event.charactersIgnoringModifiers
    return true
  }
}
