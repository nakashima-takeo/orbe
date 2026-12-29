import AppKit
import OrbeEditorCore
import os

@MainActor
final class SurfaceEditor {
  private static let log = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "dev.orbe", category: "editor-undo")

  private(set) var state = EditState(cursors: CursorList(Cursor(0)))
  let undoManager: UndoManager = {
    let manager = UndoManager()
    manager.groupsByEvent = false
    return manager
  }()
  private var open: UndoElement?
  private(set) var composition: Composition?
  private var discarding = false
  private var cursorHistory: [(cursors: CursorList, scroll: SIMD2<Double>)] = []
  static let cursorHistoryLimit = 50
  private unowned let site: EditingSite

  init(site: EditingSite) {
    self.site = site
  }

  var isComposing: Bool { composition != nil }

  func perform(_ command: EditCommand) {
    guard site.isEditable || !command.edits else { return }
    site.transact {
      finishComposition(.commit)
      guard let env = site.editingEnvironment() else { return }
      site.markBodyInteracted()
      let before = state
      let result = EditCommands.run(command, before, env)
      site.transact(
        reveal: result.reveal, of: result.revealing, upstream: result.revealingUpstream
      ) {
        record(
          result.edits, kind: result.undo, from: before.cursors, to: result.state.cursors, env.text)
        state = result.state
      }
      if let kill = result.kill { KillBuffer.contents = kill }
    }
  }

  func select(
    _ cursors: CursorList, reveal: Reveal, of range: NSRange? = nil, upstream: Bool = false
  ) {
    site.transact(reveal: reveal, of: range, upstream: upstream) {
      finishComposition(.commit)
      guard let length = site.textLength else { return }
      var cursors = cursors.map { $0.clamped(to: length) }
      cursors.normalize()
      if cursors != state.cursors { close() }
      state = EditState(cursors: cursors, mark: state.mark)
    }
  }

  func setSelection(_ range: NSRange) {
    select(CursorList(.selecting(range)), reveal: .none)
  }

  func replaceAll(with text: String) {
    site.transact(remeasure: true) {
      finishComposition(.cancel)
      guard let current = site.editingEnvironment()?.text else { return }
      let whole = TextEdit(range: NSRange(location: 0, length: current.length), replacement: text)
      let edit = whole.narrowed(replacing: current.units(in: whole.range))
      let caret = min(state.cursors.primary.selection.location, whole.replacementLength)
      if site.isEditable {
        record(
          EditBatch([edit]), kind: .other, from: state.cursors, to: CursorList(Cursor(caret)),
          current)
      } else if current.units(in: edit.range) != edit.replacement {
        close()
        guard site.deliver(EditBatch([edit])) != nil else { return }
        undoManager.removeAllActions()
      }
      state = EditState(
        cursors: CursorList(Cursor(caret)),
        mark: state.mark.map { min($0, whole.replacementLength) })
    }
  }

  func markBoundary() {
    finishComposition(.commit)
    close()
  }

  func focusDidLeave() {
    guard state.continuation != nil else { return }
    site.transact { state.continuation = nil }
  }

  func noteTransaction(from before: CursorList, edited: Bool, restored: Bool) {
    guard !edited else { return cursorHistory.removeAll() }
    guard !restored, !state.cursors.selects(like: before),
      cursorHistory.last.map({ !$0.cursors.selects(like: before) }) ?? true
    else { return }
    cursorHistory.append((before, site.surface.scrollPosition))
    if cursorHistory.count > Self.cursorHistoryLimit { cursorHistory.removeFirst() }
  }

  func undoCursors() {
    site.transact {
      finishComposition(.commit, interacted: true)
      guard let last = cursorHistory.popLast() else { return }
      site.markBodyInteracted()
      site.transact(scrollTo: last.scroll) {
        close()
        state = EditState(cursors: last.cursors, mark: state.mark)
        site.markCursorsRestored()
      }
    }
  }

  func setMarkedText(
    _ string: String, selected: NSRange, replacement: NSRange, appearance: MarkedAppearance
  ) {
    guard !discarding, site.isEditable, let text = site.editingEnvironment()?.text else { return }
    guard composition != nil || !string.isEmpty else { return }
    site.surface.userDidInput()
    let units = ContiguousArray(string.utf16)
    site.transact(reveal: .minimal) {
      guard let placed = compose(replacement, units, text) else { return }
      site.markBodyInteracted()
      if units.isEmpty { return end(.commit) }
      guard var current = composition else { return }
      current.selection = CompositionRules.innerSelection(
        selected, at: placed.marked.location, length: units.count)
      current.appearance = appearance
      composition = current
    }
  }

  func insertText(_ string: String, replacement: NSRange) {
    guard !discarding, site.isEditable, let length = site.textLength else { return }
    let range = CompositionRules.replacement(replacement, length: length)
    guard composition != nil || range != nil || !string.isEmpty else { return }
    site.surface.userDidInput()
    guard let composing = composition else {
      return perform(range.map { .replace($0, string) } ?? .insert(string))
    }
    guard let text = site.editingEnvironment()?.text else { return }
    site.transact(reveal: .minimal) {
      site.markBodyInteracted()
      if let placed = compose(replacement, ContiguousArray(string.utf16), text),
        let marked = composition?.marked, let length = site.textLength
      {
        let inner = CompositionRules.selection(composing.selection, after: placed.edit)
        let offset = inner.location - placed.edit.range.location
        let cursors = zip(state.cursors.all, marked).map { cursor, range -> Cursor in
          guard let range else { return cursor }
          let start = min(max(0, range.location + offset), length)
          return .selecting(
            NSRange(location: start, length: min(start + inner.length, length) - start))
        }
        if let list = CursorList(cursors) { state.cursors = list }
      }
      end(.commit)
    }
  }

  func unmarkText() {
    guard !discarding, composition != nil else { return }
    site.surface.userDidInput()
    site.transact {
      site.markBodyInteracted()
      end(.commit)
    }
  }

  func finishComposition(_ how: CompositionEnd, interacted: Bool = false) {
    guard composition != nil else { return }
    end(how, interacted: interacted)
    discarding = true
    site.inputContext?.discardMarkedText()
    discarding = false
  }

  private func compose(
    _ replacement: NSRange, _ units: ContiguousArray<UInt16>, _ text: TextRope
  ) -> (edit: TextEdit, marked: NSRange)? {
    let cursors = state.cursors.all
    let selection = state.cursors.primary.selection
    let target = CompositionRules.target(
      replacement, marked: composition?.range, selection: selection, length: text.length)
    let bases = cursors.indices.map { index in
      composition.flatMap { index < $0.marked.count ? $0.marked[index] : nil }
        ?? cursors[index].selection
    }
    let targets = CompositionRules.targets(target, bases: bases, in: text)
    let accepted = CompositionRules.accepted(
      targets,
      candidates: composition.map { current in cursors.indices.map { current.marked[$0] != nil } })
    let order = cursors.indices.filter { accepted[$0] }.sorted {
      targets[$0].location < targets[$1].location
    }
    let batch = EditBatch(order.map { TextEdit(range: targets[$0], replacement: units) })
    let changed = EditBatch(batch.edits.filter { text.units(in: $0.range) != $0.replacement })
    guard let result = changed.isEmpty ? text : site.deliver(changed) else { return nil }
    var placed = [NSRange?](repeating: nil, count: cursors.count)
    for (index, range) in zip(order, batch.newRanges) { placed[index] = range }
    guard let primary = placed[0] else { return nil }
    let left = cursors.indices.filter { !accepted[$0] }
    var mapped = changed.map(left.flatMap { [cursors[$0].anchor, cursors[$0].position] })[...]
    let next = placed.map { range -> Cursor in
      if let range { return Cursor(NSMaxRange(range)) }
      let anchor = mapped.removeFirst()
      return Cursor(
        selectionStart: NSRange(location: anchor, length: 0), unit: .character,
        position: mapped.removeFirst())
    }
    var current =
      composition
      ?? Composition(
        marked: [], selection: selection, appearance: MarkedAppearance(),
        cursorsBefore: state.cursors, textBefore: text, changes: .empty, replacesCommitted: false)
    if !changed.isEmpty { current.changes = current.changes.then(changed, result: result) }
    current.replacesCommitted =
      current.replacesCommitted
      || CompositionRules.replacesCommitted(
        target, marked: composition?.range, selection: selection)
    current.marked = placed
    current.selection = NSRange(location: NSMaxRange(primary), length: 0)
    composition = current
    if let list = CursorList(next) {
      state = EditState(cursors: list, mark: state.mark.map(changed.map))
    }
    return (TextEdit(range: target, replacement: units), primary)
  }

  private func end(_ how: CompositionEnd, interacted: Bool = false) {
    guard let finished = composition else { return }
    site.transact {
      if interacted { site.markBodyInteracted() }
      composition = nil
      let net = CompositionRules.net(finished.changes, before: finished.textBefore)
      switch how {
      case .commit:
        state.cursors.normalize()
        guard !net.isEmpty else { return }
        register(
          net, kind: CompositionRules.undoKind(net, replacesCommitted: finished.replacesCommitted),
          from: finished.cursorsBefore, to: state.cursors, base: finished.textBefore)
      case .cancel:
        let backward = net.inverse(of: finished.textBefore)
        guard backward.isEmpty || site.deliver(backward) != nil else { return }
        state = EditState(cursors: finished.cursorsBefore, mark: state.mark.map(backward.map))
      }
    }
  }
}

extension SurfaceEditor {
  private func record(
    _ edits: EditBatch, kind: UndoKind, from before: CursorList, to after: CursorList,
    _ text: TextRope
  ) {
    let batch = EditBatch(edits.edits.filter { text.units(in: $0.range) != $0.replacement })
    guard !batch.isEmpty else {
      if after != before { close() }
      return
    }
    guard site.deliver(batch) != nil else { return }
    register(batch, kind: kind, from: before, to: after, base: text)
  }

  private func register(
    _ batch: EditBatch, kind proposed: UndoKind, from before: CursorList, to after: CursorList,
    base: TextRope
  ) {
    let kind = UndoCoalescing.resolve(proposed, after: open?.kind)
    let removed = batch.edits.contains { base.units(in: $0.range).contains(0x0A) }
    let joins = removed && (kind == .deletingLeft || kind == .deletingRight)
    let starts = UndoCoalescing.startsNewElement(after: open?.kind, kind, joinsLines: joins)
    if starts { close() }
    if let open, !starts {
      guard let result = site.currentContent?.text else { return }
      open.append(batch, result: result, kind: kind, after: after)
    } else {
      let element = UndoElement(
        base: base, forward: batch, kind: kind, before: before, after: after)
      open = element
      undoManager.beginUndoGrouping()
      undoManager.registerUndo(withTarget: self) { $0.undo(element) }
      undoManager.endUndoGrouping()
    }
    if kind == .other { close() }
  }

  private func close() {
    open?.close()
    open = nil
  }

  private func undo(_ element: UndoElement) {
    close()
    guard let backward = element.backward else { return }
    guard apply(backward, expecting: element.forward.newRangesContent, restoring: element.before)
    else { return }
    undoManager.registerUndo(withTarget: self) { $0.redo(element) }
  }

  private func redo(_ element: UndoElement) {
    close()
    guard let backward = element.backward else { return }
    guard apply(element.forward, expecting: backward.newRangesContent, restoring: element.after)
    else { return }
    undoManager.registerUndo(withTarget: self) { $0.undo(element) }
  }

  private func apply(
    _ batch: EditBatch, expecting contents: [ContiguousArray<UInt16>], restoring cursors: CursorList
  )
    -> Bool
  {
    guard let text = site.editingEnvironment()?.text else { return false }
    let matches =
      batch.edits.count == contents.count
      && zip(batch.edits, contents).allSatisfy { edit, content in
        NSMaxRange(edit.range) <= text.length && text.units(in: edit.range) == content
      }
    guard matches else {
      Self.log.error("undo の要素が本文と一致しないので、この面の undo を空にした")
      DispatchQueue.main.async { [undoManager] in undoManager.removeAllActions() }
      return false
    }
    site.transact(reveal: .minimal) {
      guard site.deliver(batch) != nil else { return }
      site.markBodyInteracted()
      state = EditState(cursors: cursors, mark: state.mark.map(batch.map))
    }
    return true
  }
}
