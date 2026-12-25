import AppKit
import OrbeEditorCore

/// 差分の並びの区画の列——面の並びへ置く区画の列と、キーの行き先。
extension EditorDiffList {
  /// 面への 1 つのトランザクションの中で `body` を実行し、区画を置き直す仕事を一番外側の終わりで行う（置き直す中で面の並びの知らせから
  /// 頼まれた置き直しは、続けて行う）。一番外側で終えたら pane へ知らせる。
  func perform(_ body: () -> Void) {
    surfaces.transact {
      batching += 1
      body()
      if batching == 1 {
        repeat {
          needsCommit = false
          commitSections()
        } while needsCommit || !unsettled.isEmpty
        drainPendingDetach()
      } else {
        needsCommit = true
      }
      batching -= 1
    }
    if batching == 0 {
      onChange?()
    }
  }

  /// 用意している区画と、置き直しを待つ区画（→ `unsettled`）を、配置とともに面の並びへ置き直し、キーの行き先を決め直す。
  /// 置き直すのはこれらの区画だけで、並びのファイルの数に依らない——用意していない区画の中身は、畳んだかどうかだけで決まり、
  /// それが変わるのは、手放した・畳んだ・開いた区画（置き直しを待つ区画に入れる）だけ。文書の面を文書の並びから借りる・
  /// 返すのはここだけで、位置の引き継ぎもここで行う——載せる前に借り、返すのは並びから外した後。版の面を外す差分には、外す
  /// 前に先頭に見えていた所を覚えさせる。個別の差分の並びは、借りるときに文書の並びが渡す Files の先頭の所を、載せた後に
  /// 位置の引き継ぎ（`carried`）で上端に置き（初めて見せるときは、最初の変更区間へのスクロールを優先する）、返すときは、
  /// 自分の中で見せていた所を添える。一覧の差分の並びは所を添えずに返す（文書の並びが、貸す前の所に戻す）。ただし見出しの
  /// 「ファイルを開く」を押した区画の文書（→ `handingOver`）には、一覧の中で見せていた所を添える。返された所を
  /// 置くのは文書の並びで、pane が本体に載せるとき（→ `DocumentStack.placeHeldPosition`）。
  func commitSections() {
    let keys = unsettled.union(prepared.keys)
    unsettled = []
    let mounted = prepared.keys.flatMap { key -> [any TextSurface] in
      switch body(of: key) {
      case .surface(let surface): [surface]
      case .pair(let left, let right): [left, right]
      case .none, .picture, .space: []
      }
    }
    var next: [ObjectIdentifier: EditorDocument] = [:]
    for document in documents where mounted.contains(where: { $0 === document.surface }) {
      next[ObjectIdentifier(document)] = document
    }
    let leaving = lenders.filter { next[$0.key] == nil }.map { _, lender in
      (lender, lender.document.surface.readingPosition)
    }
    for key in keys { prepared[key]?.surfacesWillMove(keeping: mounted) }
    let borrowed = next.filter { lenders[$0.key] == nil }.map { key, document in
      let lender = documentStack(document)
      lenders[key] = lender
      return lender.lend()
    }
    stack.updateSections(keys.compactMap(section(of:)), layout: layout)
    for (lender, shownTop) in leaving {
      lenders[ObjectIdentifier(lender.document)] = nil
      let handsOver =
        shape == .single || handingOver.remove(ObjectIdentifier(lender.document)) != nil
      lender.giveBack(top: handsOver ? shownTop : nil)
    }
    for filesTop in borrowed {
      if let single, single.placement == .placed {
        single.carried = .reading(filesTop)
        single.viewportDidChange()
      }
    }
    for surface in mounted { surface.host = surfaceHost }
    settleKey()
  }

  /// 区画の列。用意していない区画の中身は畳んだかどうかだけで決まるので、まずその中身で全部の区画を並べ、用意している区画だけを
  /// 置き換える。
  func sections() -> [StackSection] {
    var list: [StackSection] = []
    list.reserveCapacity(entries.count + 1)
    if let lead { list.append(StackSection(id: AnyHashable(LeadSection()), body: .picture(lead))) }
    let offset = list.count
    let space = StackSection.Body.space(estimatedHeight: Theme.Layout.editorDiffEstimate)
    for entry in entries {
      list.append(section(of: entry, body: entry.collapsed ? .none : space))
    }
    for key in prepared.keys {
      guard let position = index[key] else { continue }
      list[offset + position] = section(of: entries[position], body: body(of: key))
    }
    return list
  }

  /// ファイル `key` の区画（列に無ければ nil）。
  func section(of key: EditorDiff.Key) -> StackSection? {
    index[key].map { section(of: entries[$0], body: body(of: key)) }
  }

  /// ファイル `entry` の、中身が `body` の区画。
  private func section(of entry: FileEntry, body: StackSection.Body) -> StackSection {
    StackSection(
      id: entry.id,
      header: StackSection.Header(
        zone: entry.header, height: Theme.Layout.editorDiffHeader,
        shadow: shape == .single ? .always : .whenStuck),
      body: body)
  }

  /// 区画 `key` の中身——畳んだ: 無し。用意していない・読み込み中・見せていない: 空き。表示できない: 理由の一文の絵。見せられる:
  /// インラインなら新しい側の面 1 枚、並列なら左右の面。
  func body(of key: EditorDiff.Key) -> StackSection.Body {
    if isCollapsed(key) { return .none }
    let space = StackSection.Body.space(estimatedHeight: Theme.Layout.editorDiffEstimate)
    guard let mode = presented, let diff = prepared[key] else { return space }
    switch diff.content {
    case .loading:
      return space
    case .unavailable(let reason):
      let notice = reason.notice(key.kind)
      if notices[key]?.key != notice {
        notices[key] = DiffNoticeZone(notice, language: surfaces.language())
      }
      return notices[key].map { .picture($0) } ?? space
    case .ready:
      guard let new = diff.newSurface else { return space }
      if mode == .side, let old = diff.oldSurface { return .pair(left: old, right: new) }
      return .surface(new)
    }
  }

  /// キーの行き先を決め直す。行き先の順は次のとおり（なめらかな送りの予約中・進行中は 2・3 の自動選定を行わず、着地または
  /// 中断時に決め直す）。
  /// 1. キーの行き先の区画の差分で、主（キーを受ける）入力欄がある面——主の入力欄の部品が前に寄せたときと替わったか、行き先が
  ///    並びから外れたときだけ（見せ方を替えれば、替わったものとして扱う）。最後に押した側が、置き直すたびに欄の側へ戻されない。
  /// 2. 行き先が並びから外れていれば、最後に行き先だった区画の同じ側の面（並列でなくなれば新しい側）。その区画の差分が揃うのを
  ///    待っている間は決めない（→ `awaitsDiff`）——編集していたファイルへの打鍵が、先に揃った別のファイルに入らない。
  /// 3. その区画が面を持てなければ（行き先だった区画が無いときも）、見えている中で先頭の、面を持てる区画の新しい側の面
  ///    （→ `firstVisibleKeySurface`）。
  func settleKey() {
    let current = stack.keySurface
    let field = keyDiff?.comments?.primaryField
    if field == nil { keyComposer = nil }
    if let field, field.composer !== keyComposer || current == nil, isMounted(field.surface) {
      keyComposer = field.composer
      if field.surface !== current { stack.keySurface = field.surface }
      return
    }
    guard current == nil else { return }
    guard !stack.isGliding else { return }
    if let diff = keyDiff {
      let left = keyIsLeft && presented == .side ? diff.oldSurface : nil
      if let surface = left ?? diff.newSurface, isMounted(surface) {
        stack.keySurface = surface
        return
      }
    }
    if let keySection, awaitsDiff(of: keySection) { return }
    if let surface = firstVisibleKeySurface() { stack.keySurface = surface }
  }

  /// 見えている中で先頭の、面を持てる区画（畳んだ・作れなかった・表示できない区画は飛ばす）の新しい側の面。その区画の差分が
  /// 揃うまでは nil——行き先が、差分の揃う順に依らない。
  private func firstVisibleKeySurface() -> (any TextSurface)? {
    for id in stack.visibleSections {
      guard let key = id.base as? EditorDiff.Key, !isCollapsed(key) else { continue }
      if awaitsDiff(of: key) { return nil }
      guard let diff = prepared[key], diff.content == .ready, let surface = diff.newSurface else {
        continue
      }
      return isMounted(surface) ? surface : nil
    }
    return nil
  }

  /// 区画 `key` の差分が揃うのを待っている——これから用意するか、読み込み中（畳んだ・作れなかった・表示できない区画は、待っても
  /// 面を持たないので false）。
  private func awaitsDiff(of key: EditorDiff.Key) -> Bool {
    guard !isCollapsed(key), !failed.contains(key) else { return false }
    return prepared[key].map { $0.content == .loading } ?? true
  }

  /// 面 `surface` が見せている区画の中身に載っている。
  func isMounted(_ surface: any TextSurface) -> Bool {
    guard presented != nil else { return false }
    return prepared.contains { key, diff in
      !isCollapsed(key) && diff.content == .ready
        && (diff.newSurface === surface || (presented == .side && diff.oldSurface === surface))
    }
  }

  /// 利用者の操作により、未完了の見せる頼みを捨てる（強調は時間まで残す）。
  private func cancelPendingReveal() {
    revealing = nil
    pendingReveal = nil
    for diff in prepared.values { diff.userDidInput() }
  }

  /// キーの行き先の区画と補助状態を消す。
  func clearKeySection() {
    keySection = nil
    keyIsLeft = false
    keyComposer = nil
  }

  /// 先頭の絵の区画の id。
  private struct LeadSection: Hashable {}
}

extension EditorDiffList: SurfaceStackDelegate {
  /// 見えている区画か近くの区画が変わった——用意する区画を合わせ、近くの区画の外の見出しの値を忘れる（描き直すときに導く）。
  func stackDidChangeSections(_ stack: any SurfaceStack) {
    let nearby = Set(stack.nearbySections.compactMap { $0.base as? EditorDiff.Key })
    for key in derivedHeaders.subtracting(nearby) { header(of: key)?.forget() }
    derivedHeaders.formIntersection(nearby)
    perform { update() }
    refreshHeaders()
  }

  /// キーの行き先の面が変わった——その面の区画と、並列の左の面かを覚える。
  func stackDidChangeKeySurface(_ stack: any SurfaceStack) {
    guard let surface = stack.keySurface else { return }
    for (key, diff) in prepared {
      if diff.newSurface === surface || diff.oldSurface === surface {
        keySection = key
        keyIsLeft = diff.oldSurface === surface
        if diff.document != nil || shape == .files { onChange?() }
        return
      }
    }
  }

  /// 利用者が並びを操作した——見せる頼みを捨てる（読んでいる最中・返信を打っている最中に、後から置かれたスレッドへ画面を
  /// 動かさない）。
  func stackDidReceiveUserInput(_ stack: any SurfaceStack) {
    cancelPendingReveal()
  }

  func stack(_ stack: any SurfaceStack, didDragDividerToLeft left: CGFloat) {
    onDividerDrag?(left)
  }

  func stackDidDoubleClickDivider(_ stack: any SurfaceStack) {
    onDividerReset?()
  }

  /// なめらかな送りが着地または中断で終わった——送り中に抑えていたキーの行き先の自動選定を、止まった位置で決め直す。
  func stackDidEndGlide(_ stack: any SurfaceStack) {
    perform { update() }
  }

  /// 載っている面の本文へ利用者操作があった——変更行選択を解除する。
  func stack(_ stack: any SurfaceStack, didInteractWithBodyOf surface: any TextSurface) {
    if lineSelection != nil { clearLineSelection() }
  }
}
