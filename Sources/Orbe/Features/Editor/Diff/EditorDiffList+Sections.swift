import AppKit
import OrbeEditorCore

/// 差分の並びの区画の列——面の並びへ置く区画の列と、キーの行き先。
extension EditorDiffList {
  /// 面への 1 つのトランザクションの中で `body` を実行し、区画の列を置き直す仕事を一番外側の終わりで行う（置き直す中で面の並びの知らせから
  /// 頼まれた置き直しは、続けて行う）。一番外側で終えたら pane へ知らせる。
  func perform(_ body: () -> Void) {
    surfaces.transact {
      batching += 1
      body()
      if batching == 1 {
        repeat {
          needsCommit = false
          commitSections()
        } while needsCommit
      } else {
        needsCommit = true
      }
      batching -= 1
    }
    if batching == 0 { onChange?() }
  }

  /// 区画の列と配置を面の並びへ置き、キーの行き先を決め直す。文書の面を並びへ載せる・外すのはここだけで、位置の引き継ぎも
  /// ここで行う——載せる前に Files で見せていた先頭の所を覚え、外すときは、個別なら並びの中で見せていた所、一覧なら覚えた
  /// Files の所を、外した後の面の先頭に置く。個別は、載せた後に覚えた Files の所を位置の引き継ぎ（`carried`）で上端に置く
  /// （初めて見せるときは、最初の変更区間へのスクロールを優先する）。
  func commitSections() {
    let sections = sections()
    let mounted = sections.flatMap { section -> [any TextSurface] in
      switch section.body {
      case .surface(let surface): [surface]
      case .pair(let left, let right): [left, right]
      case .none, .picture, .space: []
      }
    }
    var next: [ObjectIdentifier: EditorDocument] = [:]
    for document in documents where mounted.contains(where: { $0 === document.surface }) {
      next[ObjectIdentifier(document)] = document
    }
    let leaving = mountedDocuments.filter { next[$0.key] == nil }.map {
      ($0.value, $0.value.document.surface.viewport.top)
    }
    let arriving = next.filter { mountedDocuments[$0.key] == nil }.map {
      ($0.value, $0.value.surface.viewport.top)
    }
    stack.setSections(sections, layout: layout)
    for (entry, shownTop) in leaving {
      mountedDocuments[ObjectIdentifier(entry.document)] = nil
      entry.document.surface.scroll(to: shape == .single ? shownTop : entry.filesTop)
    }
    for (document, filesTop) in arriving {
      mountedDocuments[ObjectIdentifier(document)] = (document, filesTop)
      if let single, single.placement == .placed {
        single.carried = .position(filesTop)
        single.viewportDidChange()
      }
    }
    for surface in mounted { surface.host = surfaceHost }
    settleKey()
  }

  /// 区画の列。
  func sections() -> [StackSection] {
    var list: [StackSection] = []
    list.reserveCapacity(files.count + 1)
    if let lead { list.append(StackSection(id: AnyHashable(LeadSection()), body: .picture(lead))) }
    let shadow: StackHeaderShadow = shape == .single ? .always : .whenStuck
    for key in files {
      guard let header = headers[key] else { continue }
      list.append(
        StackSection(
          id: AnyHashable(key),
          header: StackSection.Header(
            zone: header, height: Theme.Layout.editorDiffHeader, shadow: shadow),
          body: body(of: key)))
    }
    return list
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

  /// キーの行き先を決め直す。行き先の順は次のとおり。
  /// 1. キーの行き先の区画の差分で、主（キーを受ける）入力欄がある面。
  /// 2. 行き先が並びから外れていれば、最後に行き先だった区画の同じ側の面（並列でなくなれば新しい側）。
  /// 3. それも無ければ、見えている中で先頭の、用意した区画の新しい側の面。
  func settleKey() {
    let current = stack.keySurface
    if let field = keyDiff?.comments?.primaryFieldSurface, field !== current, isMounted(field) {
      stack.keySurface = field
      return
    }
    guard current == nil else { return }
    if let diff = keyDiff {
      let left = keyIsLeft && presented == .side ? diff.oldSurface : nil
      if let surface = left ?? diff.newSurface, isMounted(surface) {
        stack.keySurface = surface
        return
      }
    }
    for id in stack.visibleSections {
      guard let key = id.base as? EditorDiff.Key, let surface = prepared[key]?.newSurface,
        isMounted(surface)
      else { continue }
      stack.keySurface = surface
      return
    }
  }

  /// 面 `surface` が見せている区画の中身に載っている。
  func isMounted(_ surface: any TextSurface) -> Bool {
    guard presented != nil else { return false }
    return prepared.contains { key, diff in
      !isCollapsed(key) && diff.content == .ready
        && (diff.newSurface === surface || (presented == .side && diff.oldSurface === surface))
    }
  }

  /// 先頭の絵の区画の id。
  private struct LeadSection: Hashable {}
}
