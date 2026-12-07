import Foundation

/// タブ行 1 回ぶんの投影。セル（タブ 1 枚の描画に要るもの）とセグメント構造を 1 つの値にまとめ、
/// `StatusRowView` はこの値だけを辿る。タブ集合とセグメント構造を別々の observable に置くと、
/// 入れ子 ForEach の子更新が古い構造で新しい集合を引く窓ができる（別々に代入される以上、
/// View が両方を別々に読む構造そのものが不整合を持つ）。controller が `SessionStore.segments(of:)`
/// から組んで `StatusRowModel.strip` へ 1 回で代入し、幅計算もこの値から出す。
struct TabStrip: Equatable {
  /// タブ 1 枚。`index` は平坦なタブ index（`selection` の `.tab`・`editingIndex`・`onSelect` と同じ空間）で、
  /// 連の順に 0 から連番＝`cells` の位置と一致する（組み手が保証する）。
  struct Cell: Equatable, Identifiable {
    let index: Int
    let title: String
    let glyph: AgentStateIcon.Kind?
    /// タブの同一性（`WorkspaceTab.id`）。流し込まないホスト（gallery 等）では nil。
    let tabId: Int?
    let canResetAgentState: Bool
    var id: Int { index }

    init(
      index: Int, title: String, glyph: AgentStateIcon.Kind?, tabId: Int?,
      canResetAgentState: Bool? = nil
    ) {
      self.index = index
      self.title = title
      self.glyph = glyph
      self.tabId = tabId
      self.canResetAgentState = canResetAgentState ?? (glyph != nil && tabId != nil)
    }
  }

  /// 隣接する同 worktree のタブの連。
  struct Segment: Equatable {
    let cells: [Cell]
    /// worktree 識別色番号（`worktreeBar` / `worktreeTint` / `worktreeFrame` 共通の index）。
    let colorIndex: Int
    /// 連の名前（その worktree が checkout しているブランチ名。取れなければフォルダ名）。タブ追加メニューの見出しが読む。
    let name: String
    var range: Range<Int> { (cells.first?.index ?? 0)..<((cells.last?.index ?? -1) + 1) }
    /// グループ＝2 枚以上の連か（述語は `StatusTabLayout.isGroup` の 1 つ）。
    var isGroup: Bool { StatusTabLayout.isGroup(range) }
  }

  var segments: [Segment] = []

  var cells: [Cell] { segments.flatMap(\.cells) }
  var count: Int { segments.reduce(0) { $0 + $1.cells.count } }
  var ranges: [Range<Int>] { segments.map(\.range) }
  var colorIndices: [Int] { segments.map(\.colorIndex) }
  var titles: [String] { cells.map(\.title) }
  var glyphs: [AgentStateIcon.Kind?] { cells.map(\.glyph) }
  var tabIds: [Int?] { cells.map(\.tabId) }
  /// 掴みが凍結している構造＝連ごとのタブ同一性。集合・順序・連の分割のどれが変わっても変わる
  /// （タイトル・グリフだけの更新では変わらない）。掴みの破棄トリガはこれを観る。
  var dragStructure: [[Int?]] { segments.map { $0.cells.map(\.tabId) } }

  /// 選んでいるタブを含む連の番号。ボード・空・範囲外の選択では nil。
  func segmentIndex(of selection: StatusRowModel.Selection) -> Int? {
    guard case .tab(let i) = selection else { return nil }
    return segments.firstIndex { $0.range.contains(i) }
  }

  init(segments: [Segment] = []) {
    self.segments = segments
  }

  /// 平坦な列から組む。テスト・ギャラリー用——本番は controller が `init(segments:)` で構造化して組む。
  /// `segments` を渡さなければ全タブ単独。`glyphs`／`tabIds`／`colorIndices`／`names` は足りない分を nil／0／空で埋める。
  init(
    titles: [String], glyphs: [AgentStateIcon.Kind?] = [], tabIds: [Int] = [],
    segments: [Range<Int>]? = nil, colorIndices: [Int] = [], names: [String] = []
  ) {
    let ranges = segments ?? StatusTabLayout.singletons(count: titles.count)
    self.segments = ranges.enumerated().map { s, r in
      Segment(
        cells: r.map { i in
          Cell(
            index: i, title: titles[i],
            glyph: glyphs.indices.contains(i) ? glyphs[i] : nil,
            tabId: tabIds.indices.contains(i) ? tabIds[i] : nil)
        },
        colorIndex: colorIndices.indices.contains(s) ? colorIndices[s] : 0,
        name: names.indices.contains(s) ? names[s] : "")
    }
  }
}
