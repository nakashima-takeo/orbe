import Foundation
import TreeSitter

final class SyntaxLayers {
  static let block = 16_384
  static let margin = 16_384
  static let maximumDepth = 4

  private let registry: LanguageRegistry
  private let parser: SyntaxParser
  private let cursor = QueryCursor()
  private let root: SyntaxLayer
  private var injections = InjectionLayers()
  private var injectionRules: [String: GrammarRules?] = [:]
  private var text = TextRope()
  private var invalidated = IndexSet()
  var isCancelled: Bool { parser.cancellation.isCancelled }

  init(rules: GrammarRules, registry: LanguageRegistry, cancellation: SyntaxCancellation) {
    self.registry = registry
    parser = SyntaxParser(cancellation: cancellation)
    root = SyntaxLayer(rules: rules, depth: 0, parent: nil, isCombined: false, parts: [])
  }

  var allLayers: [Placed] { [placedRoot] + injections.all }

  private var placedRoot: Placed { Placed(layer: root, origin: 0, row: 0) }

  func parseAll(_ text: TextRope) {
    self.text = text
    parse(placedRoot)
  }

  func apply(_ edits: some Collection<VersionedEdit>, text: TextRope) -> IndexSet {
    self.text = text
    var edited = IndexSet()
    for record in edits {
      let edit = record.edit
      invalidated = edit.track(invalidated)
      edited = edit.track(edited)
      let location = edit.range.location
      edited.insert(
        integersIn: edit.replacementLength > 0
          ? location..<(location + edit.replacementLength) : max(0, location - 1)..<(location + 1))
      root.edit(TSInputEdit(record, origin: 0, row: 0))
      invalidated.formUnion(edit.track(injections.apply(record)))
    }
    for layer in injections.combined where layer.rangesReplaced {
      parse(Placed(layer: layer, origin: 0, row: 0))
    }
    return edited.union(parse(placedRoot))
  }

  func takeInvalidated() -> IndexSet {
    defer { invalidated = IndexSet() }
    return invalidated.intersection(IndexSet(integersIn: 0..<text.length))
  }

  func roles(in range: NSRange) -> [HighlightSpan] {
    var result: [HighlightSpan] = []
    var start = max(0, range.location)
    let end = min(NSMaxRange(range), text.length)
    while start < end, !isCancelled {
      let piece = start..<min(end, (start / Self.block + 1) * Self.block)
      resolveInjections(in: piece)
      result += paint(piece)
      start = piece.upperBound
    }
    return result
  }

  @discardableResult
  private func parse(_ placed: Placed) -> IndexSet {
    let layer = placed.layer
    guard !isCancelled, layer.needsParse || layer.tree == nil else { return IndexSet() }
    let isRoot = layer === root
    let ranges = layer.includedRanges
    guard isRoot || !ranges.isEmpty else {
      invalidated.formUnion(injections.drop([placed]))
      return IndexSet()
    }
    let old = layer.rules.grammar.reusesTrees ? layer.tree : nil
    if layer.rangesReplaced { old?.prepareToExtend(to: ranges) }
    let outcome = parser.parse(
      layer.rules.language, ranges: ranges, old: old, text: text, origin: placed.origin)
    guard case .parsed(let tree) = outcome else {
      if case .rejected = outcome { invalidated.formUnion(injections.drop([placed])) }
      return IndexSet()
    }
    var changed = IndexSet()
    if let old = layer.tree, old.hasError == tree.hasError {
      for range in old.changedRanges(to: tree) {
        let from = min(placed.origin + range.lowerBound / 2, text.length)
        let to = min(placed.origin + (range.upperBound + 1) / 2, text.length)
        if from < to { changed.insert(integersIn: from..<to) }
      }
    } else if isRoot {
      changed.insert(integersIn: 0..<text.length)
    } else {
      changed = placed.whole.intersection(IndexSet(integersIn: 0..<text.length))
    }
    layer.tree = tree
    layer.needsParse = false
    layer.rangesReplaced = false
    if !isRoot { invalidated.formUnion(changed) }
    return changed
  }

  private func resolveInjections(in piece: Range<Int>) {
    var parents = [placedRoot]
    for depth in 0..<Self.maximumDepth {
      var taken: [RestoreKey: [Placed]] = [:]
      var asked = parents
      for child in injections.uncombined(atDepth: depth + 1, touching: piece).reversed() {
        injections.remove(at: child.index)
        taken[RestoreKey(child.placed), default: []].append(child.placed)
        if let parent = child.placed.layer.parent, parent.isCombined,
          !asked.contains(where: { $0.layer === parent })
        {
          asked.append(Placed(layer: parent, origin: 0, row: 0))
        }
      }
      for parent in asked where parent.layer.rules.injections != nil {
        parse(parent)
        guard !isCancelled else { return }
        if !parent.layer.detached, parent.layer.tree != nil {
          resolveChildren(of: parent, in: piece, restoring: &taken)
        }
      }
      let leftovers = taken.values.flatMap { $0 }
      if !leftovers.isEmpty { invalidated.formUnion(injections.drop(leftovers)) }
      parents = injections.intersecting(piece).filter { $0.layer.depth == depth + 1 }
    }
  }

  private func resolveChildren(
    of parent: Placed, in piece: Range<Int>, restoring taken: inout [RestoreKey: [Placed]]
  ) {
    var combinedParts: [Grammar: [InjectionPart]] = [:]
    for injection in injections(of: parent, in: piece) {
      if injection.combined {
        combinedParts[injection.rules.grammar, default: []].append(injection.combinedPart)
        continue
      }
      let candidate = injection.placed()
      let key = RestoreKey(candidate)
      let match = injection.globalMatch
      if let index = taken[key]?.lastIndex(where: {
        $0.layer.parent === parent.layer && $0.origin <= match.lowerBound
      }), let old = taken[key]?.remove(at: index) {
        old.layer.parts[0].match = (match.lowerBound - old.origin)..<(match.upperBound - old.origin)
        injections.insert(old)
      } else {
        injections.insert(candidate)
        invalidated.formUnion(candidate.whole)
      }
    }
    resolveCombined(of: parent.layer, in: piece, found: combinedParts)
  }

  private func resolveCombined(
    of parent: SyntaxLayer, in piece: Range<Int>, found: [Grammar: [InjectionPart]]
  ) {
    var found = found
    var emptied: [Placed] = []
    for layer in injections.combined where layer.parent === parent {
      let before = layer.parts
      var parts = before.filter { !$0.match.touches(piece) }
      parts += found.removeValue(forKey: layer.rules.grammar) ?? []
      parts.sort { $0.match.lowerBound < $1.match.lowerBound }
      if parts.isEmpty {
        emptied.append(Placed(layer: layer, origin: 0, row: 0))
      } else if !InjectionPart.same(parts, before) {
        layer.parts = parts
        layer.needsParse = true
        layer.rangesReplaced = true
        parse(Placed(layer: layer, origin: 0, row: 0))
      }
    }
    if !emptied.isEmpty { invalidated.formUnion(injections.drop(emptied)) }
    for grammar in Grammar.allCases {
      guard var parts = found[grammar], let rules = registry.rules(for: grammar) else { continue }
      parts.sort { $0.match.lowerBound < $1.match.lowerBound }
      let layer = SyntaxLayer(
        rules: rules, depth: parent.depth + 1, parent: parent, isCombined: true, parts: parts)
      injections.append(combined: layer)
      parse(Placed(layer: layer, origin: 0, row: 0))
    }
  }

  private func injections(of parent: Placed, in piece: Range<Int>) -> [Injection] {
    guard let bytes = parent.bytes(of: piece), let query = parent.layer.rules.injections,
      let content = query.content, let tree = parent.layer.tree
    else { return [] }
    let text = text
    var found: [Injection] = []
    cursor.matches(
      of: query.query, in: tree.root, bounds: QueryBounds(range: bytes),
      text: { parent.text(of: $0, in: text) },
      each: { match in
        if let injection = injection(of: match, query: query, content: content, parent: parent),
          injection.globalMatch.touches(piece)
        {
          found.append(injection)
        }
      })
    return found
  }

  private func injection(
    of match: TSQueryMatch, query: InjectionQuery, content: UInt32, parent: Placed
  ) -> Injection? {
    let captures = UnsafeBufferPointer(start: match.captures, count: Int(match.capture_count))
    guard
      let first = captures.min(by: { ts_node_start_byte($0.node) < ts_node_start_byte($1.node) })
    else { return nil }
    let contents = captures.filter { $0.index == content }.map(\.node)
    let languageNode = captures.first { $0.index == query.language }?.node
    let pattern = query.patterns[Int(match.pattern_index)]
    guard !contents.isEmpty,
      let name = languageNode.map({ parent.text(of: $0, in: text) }) ?? pattern.language,
      let rules = rules(forInjection: name)
    else { return nil }
    let ranges = Injection.contentRanges(
      contents, includesChildren: pattern.includesChildren,
      within: parent.layer === root ? nil : parent.layer.includedRanges)
    guard !ranges.isEmpty else { return nil }
    return Injection(
      rules: rules, parent: parent, combined: pattern.combined,
      matchStartByte: Int(ts_node_start_byte(first.node)),
      matchStartPoint: ts_node_start_point(first.node),
      matchEndByte: captures.map { Int(ts_node_end_byte($0.node)) }.max() ?? 0, ranges: ranges)
  }

  private func rules(forInjection name: String) -> GrammarRules? {
    if let cached = injectionRules[name] { return cached }
    let rules = registry.rules(forInjection: name)
    injectionRules[name] = rules
    return rules
  }

  private func paint(_ piece: Range<Int>) -> [HighlightSpan] {
    var captures: [PaintedCapture] = []
    for placed in [placedRoot] + injections.intersecting(piece) {
      let clip = placed.layer === root ? [piece] : placed.clip(to: piece)
      guard !clip.isEmpty else { continue }
      parse(placed)
      guard !isCancelled else { return [] }
      guard !placed.layer.detached else { continue }
      cursor.collectHighlights(of: placed, in: piece, clip: clip, text: text, into: &captures)
    }
    return PaintedCapture.flatten(captures)
  }
}
