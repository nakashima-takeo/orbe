import Foundation
import OrbeEditorCore

/// 検索対象の文字列 1 つの、会話の中での所在。
struct HarnessSearchFragmentID: Hashable, Sendable {
  enum Part: Hashable, Sendable {
    case step(String)
    case body(Int)
    case block(Int)
    case listItem(Int)
    case cell(row: Int, column: Int)
    case line(Int)
    case headline
    case summary
    case verb
    case main
    case model
    case cli
    case note
    case path
    case text
    case duration
    case from
    case to
  }

  let itemId: String
  var parts: [Part] = []

  func appending(_ part: Part) -> Self {
    HarnessSearchFragmentID(itemId: itemId, parts: parts + [part])
  }
}

struct HarnessSearchMatch: Equatable, Sendable {
  /// 一致を隠しうる折りたたみ。
  struct Expansion: Equatable, Sendable {
    let id: String
    /// 畳まれていても見えている行の文字列。
    let row: HarnessSearchFragmentID
  }

  let fragment: HarnessSearchFragmentID
  /// 同じ文字列の中で何番目の一致か。
  let ordinal: Int
  /// 見せるために開く折りたたみ（外側から順）。
  let expansions: [Expansion]

  func isSameLocation(as other: Self) -> Bool {
    fragment == other.fragment && ordinal == other.ordinal
  }
}

/// 画面に出る文字列を会話の順にたどり、一致の数と所在を求める純関数。
enum HarnessStreamSearchIndex {
  /// 会話全体で集める一致の上限。
  static let limit = TextSearch.limit

  /// 1 つの文字列の中の一致。一致を数える側と画面に描く側が共用する。
  static func ranges(of needle: String, in string: String) -> [NSRange] {
    guard !needle.isEmpty, !string.isEmpty else { return [] }
    return TextSearch.matches(of: needle, in: TextRope(string))
  }

  /// 表示項目 1 件の一致（会話の順）。呼び出し側が項目ごとにキャッシュする。
  static func matches(
    of needle: String, in item: HarnessStreamItem, language: Language, now: Date
  ) -> [HarnessSearchMatch] {
    var collector = Collector(
      needle: needle, localization: LocalizationStore(language: language), now: now)
    collector.collect(item)
    return collector.matches
  }

  /// 描画時刻で文字列が変わる項目か（一致を使い回せない）。
  static func dependsOnTime(_ item: HarnessStreamItem) -> Bool {
    switch item.kind {
    case .userTurn, .assistantMessage, .turnMeta:
      false
    case .log(let log):
      dependsOnTime(log)
    case .workGroup(let group):
      group.steps.contains { dependsOnTime($0.log) }
    case .parentHandoff(let handoff):
      handoff.reason?.resetAt != nil
    }
  }

  private static func dependsOnTime(_ log: HarnessStreamLogItem) -> Bool {
    log.verb.dependsOnTime || log.main.dependsOnTime || log.note?.dependsOnTime == true
      || log.bodyBlocks.contains { block in
        if case .detailLine(let text) = block { return text.dependsOnTime }
        return false
      }
  }
}

private struct Collector {
  let needle: String
  let localization: LocalizationStore
  let now: Date
  var matches: [HarnessSearchMatch] = []

  mutating func collect(_ item: HarnessStreamItem) {
    let root = HarnessSearchFragmentID(itemId: item.id)
    switch item.kind {
    case .userTurn(let skill, let text):
      add(HarnessStreamItem.userTurnText(skill: skill, text: text), at: root.appending(.text))
    case .assistantMessage(let blocks, _):
      collect(blocks, at: root)
    case .workGroup(let group):
      collect(group, at: root)
    case .log(let log):
      collectHeader(log, at: root)
      collectBody(
        log, at: root, expanding: [.init(id: log.id, row: root.appending(.verb))])
    case .turnMeta(let display):
      collect(display, at: root)
    case .parentHandoff(let handoff):
      collect(handoff, at: root)
    }
  }

  private mutating func add(
    _ string: String, at fragment: HarnessSearchFragmentID,
    expanding expansions: [HarnessSearchMatch.Expansion] = []
  ) {
    for ordinal in HarnessStreamSearchIndex.ranges(of: needle, in: string).indices {
      matches.append(
        HarnessSearchMatch(fragment: fragment, ordinal: ordinal, expansions: expansions))
    }
  }

  private mutating func add(
    _ text: HarnessDisplayText, at fragment: HarnessSearchFragmentID,
    expanding expansions: [HarnessSearchMatch.Expansion] = []
  ) {
    add(text.resolve(with: localization, now: now), at: fragment, expanding: expansions)
  }

  // MARK: - 回答

  private mutating func collect(
    _ blocks: [HarnessMarkdownBlock], at parent: HarnessSearchFragmentID
  ) {
    for (index, block) in blocks.enumerated() {
      let fragment = parent.appending(.block(index))
      switch block {
      case .heading(_, let runs), .paragraph(let runs):
        add(runs.plainText, at: fragment)
      case .codeBlock(_, let code):
        add(code, at: fragment)
      case .table(let table):
        for (row, cells) in ([table.headers] + table.rows).enumerated() {
          for (column, runs) in cells.enumerated() {
            add(runs.plainText, at: fragment.appending(.cell(row: row, column: column)))
          }
        }
      case .list(let list):
        for (itemIndex, item) in list.items.enumerated() {
          collect(item.blocks, at: fragment.appending(.listItem(itemIndex)))
        }
      case .blockQuote(let inner):
        collect(inner, at: fragment)
      case .thematicBreak:
        break
      }
    }
  }

  // MARK: - 作業まとめ行・ログ

  private mutating func collect(_ group: HarnessWorkGroup, at root: HarnessSearchFragmentID) {
    add(group.headline(localization), at: root.appending(.headline))
    if let summary = group.summary(localization, now: now) {
      add(summary.text, at: root.appending(.summary))
    }
    guard group.isExpandable else { return }
    let steps = HarnessSearchMatch.Expansion(id: group.id, row: root.appending(.headline))
    for step in group.steps {
      let fragment = root.appending(.step(step.id))
      if !group.usesSingleStepDirectBody {
        collectHeader(step.log, at: fragment, expanding: [steps])
      }
      // 直出しの詳細でもステップを開く。次のステップが加わって一覧へ変わったときに、詳細が畳まれないようにする。
      let details = HarnessSearchMatch.Expansion(id: step.id, row: fragment.appending(.verb))
      collectBody(step.log, at: fragment, expanding: [steps, details])
    }
  }

  private mutating func collectHeader(
    _ log: HarnessStreamLogItem, at fragment: HarnessSearchFragmentID,
    expanding expansions: [HarnessSearchMatch.Expansion] = []
  ) {
    add(log.verb, at: fragment.appending(.verb), expanding: expansions)
    add(log.main, at: fragment.appending(.main), expanding: expansions)
    if let pair = log.modelPair {
      add(pair.shortDisplayLabel, at: fragment.appending(.model), expanding: expansions)
    }
    if let note = log.note {
      add(note, at: fragment.appending(.note), expanding: expansions)
    }
  }

  private mutating func collectBody(
    _ log: HarnessStreamLogItem, at parent: HarnessSearchFragmentID,
    expanding expansions: [HarnessSearchMatch.Expansion]
  ) {
    for (index, block) in log.bodyBlocks.enumerated() {
      let fragment = parent.appending(.body(index))
      switch block {
      case .prose(let text), .code(let text):
        add(text, at: fragment, expanding: expansions)
      case .detailLine(let text):
        add(text, at: fragment, expanding: expansions)
      case .diff(let path, let result, let source):
        add(
          HarnessDiffText.displayPath(path, isApplied: source != nil),
          at: fragment.appending(.path), expanding: expansions)
        add(HarnessDiffText.body(of: result), at: fragment.appending(.text), expanding: expansions)
      case .sessionLink:
        break
      }
    }
  }

  // MARK: - 完了メタ・CLI 切替の境界線

  private mutating func collect(
    _ display: HarnessTurnMetaDisplay, at root: HarnessSearchFragmentID
  ) {
    if let pair = display.modelPair {
      add(pair, at: root)
    } else if let model = display.modelOnly {
      add(model, at: root.appending(.model))
    }
    if let duration = display.duration {
      add(duration, at: root.appending(.duration))
    }
  }

  private mutating func add(
    _ pair: HarnessModelPairParts, at fragment: HarnessSearchFragmentID,
    expanding expansions: [HarnessSearchMatch.Expansion] = []
  ) {
    if let model = pair.namedModel {
      add(model, at: fragment.appending(.model), expanding: expansions)
    }
    add(pair.cliLabel, at: fragment.appending(.cli), expanding: expansions)
  }

  private mutating func collect(
    _ handoff: HarnessParentHandoffItem, at root: HarnessSearchFragmentID
  ) {
    let labels = handoff.dividerLabels
    add(labels.from, at: root.appending(.from))
    add(labels.to, at: root.appending(.to))
    if let note = handoff.excludedMCPNote(localization) {
      add(note, at: root.appending(.note))
    }
    let expansions = [
      HarnessSearchMatch.Expansion(id: handoff.id, row: root.appending(.from))
    ]
    for (index, line) in handoff.detailLines.enumerated() {
      let fragment = root.appending(.line(index))
      switch line {
      case .text(let text), .heading(let text), .more(let text):
        add(text, at: fragment, expanding: expansions)
      case .changedFile(let file):
        add(file.displayPath, at: fragment, expanding: expansions)
      case .child(let child):
        add(child.id, at: fragment.appending(.main), expanding: expansions)
        if let role = child.role {
          add(role, at: fragment.appending(.note), expanding: expansions)
        }
        add(child.modelPair, at: fragment, expanding: expansions)
      }
    }
  }
}
