import Foundation

struct TabStrip: Equatable {
  struct Cell: Equatable, Identifiable {
    let index: Int
    let title: String
    let glyph: AgentStateIcon.Kind?
    let tabId: Int?
    let canResetAgentState: Bool
    let queuedInstructions: [QueuedInstruction]
    var id: Int { index }

    init(
      index: Int, title: String, glyph: AgentStateIcon.Kind?, tabId: Int?,
      canResetAgentState: Bool? = nil, queuedInstructions: [QueuedInstruction] = []
    ) {
      self.index = index
      self.title = title
      self.glyph = glyph
      self.tabId = tabId
      self.canResetAgentState = canResetAgentState ?? (glyph != nil && tabId != nil)
      self.queuedInstructions = queuedInstructions
    }
  }

  struct Segment: Equatable {
    let cells: [Cell]
    let colorIndex: Int
    let name: String
    let isJob: Bool
    var range: Range<Int> { (cells.first?.index ?? 0)..<((cells.last?.index ?? -1) + 1) }
    var isGroup: Bool { StatusTabLayout.isGroup(range) }
  }

  var segments: [Segment] = []

  var cells: [Cell] { segments.flatMap(\.cells) }
  var count: Int { segments.reduce(0) { $0 + $1.cells.count } }
  var ranges: [Range<Int>] { segments.map(\.range) }
  var jobStart: Int { segments.firstIndex(where: \.isJob) ?? segments.count }
  var colorIndices: [Int] { segments.map(\.colorIndex) }
  var titles: [String] { cells.map(\.title) }
  var glyphs: [AgentStateIcon.Kind?] { cells.map(\.glyph) }
  var tabIds: [Int?] { cells.map(\.tabId) }
  var dragStructure: [[Int?]] { segments.map { $0.cells.map(\.tabId) } }

  func plusSegment(for selection: StatusRowModel.Selection) -> Int? {
    guard case .tab(let i) = selection else { return nil }
    return segments.firstIndex { !$0.isJob && $0.range.contains(i) }
  }

  init(segments: [Segment] = []) {
    self.segments = segments
  }

  init(
    titles: [String], glyphs: [AgentStateIcon.Kind?] = [], tabIds: [Int] = [],
    segments: [Range<Int>]? = nil, colorIndices: [Int] = [], names: [String] = [],
    jobStart: Int? = nil, queuedInstructions: [Int: [QueuedInstruction]] = [:]
  ) {
    let ranges = segments ?? StatusTabLayout.singletons(count: titles.count)
    self.segments = ranges.enumerated().map { s, r in
      Segment(
        cells: r.map { i in
          Cell(
            index: i, title: titles[i],
            glyph: glyphs.indices.contains(i) ? glyphs[i] : nil,
            tabId: tabIds.indices.contains(i) ? tabIds[i] : nil,
            queuedInstructions: queuedInstructions[i] ?? [])
        },
        colorIndex: colorIndices.indices.contains(s) ? colorIndices[s] : 0,
        name: names.indices.contains(s) ? names[s] : "",
        isJob: s >= jobStart ?? ranges.count)
    }
  }
}
