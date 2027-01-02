import SwiftUI

@Observable final class PaletteModel {
  struct RowItem {
    var label: String
    var chevron = false
    var enabled = true
    var sectionHeader = false
    var failure = false
    var dimmed = false
    var inherited = false
    var leading: AnyView?
    var detail: String?
    var createStyle = false
    var customContent: AnyView?
    var stableId: String?
    var trailingHoverActions: AnyView?
    var pinned = false
    // 利用者が選ぶまで、選択を置かない行。
    var needsExplicitSelection = false
  }

  var rows: [RowItem] = []

  var pinnedRowIndex: Int? { rows.last?.pinned == true ? rows.count - 1 : nil }

  struct RowAccessory {
    var row: Int
    var view: AnyView
  }

  var rowAccessory: RowAccessory?

  private var selection = ModalSelection(0)

  var selected: Int {
    get { selection.value }
    set {
      let previous = selection.value
      selection.value = newValue
      if newValue != previous {
        scrollEdgeRequest = nil
        onSelectionChanged?(newValue)
      }
    }
  }

  var onSelectionChanged: ((Int) -> Void)?

  var inputModality: InputModality {
    get { selection.modality }
    set { selection.modality = newValue }
  }

  func hoverSelect(_ i: Int) {
    let previous = selection.value
    selection.hoverSelect(i)
    if selection.value != previous {
      scrollEdgeRequest = nil
      onSelectionChanged?(selection.value)
    }
  }
  func place(_ i: Int) {
    let previous = selection.value
    selection.value = i
    if i != previous {
      clearBottomScrollEdgeRequest()
    }
  }
  func restoreSelection(_ i: Int) {
    let previous = selection.value
    selection.restore(i)
    if selection.value != previous {
      clearBottomScrollEdgeRequest()
    }
  }
  var breadcrumb: String?
  var breadcrumbContent: AnyView?
  struct HeaderPill: Identifiable {
    var label: String
    var accent = false
    var id: String { label }
  }

  var headerPills: [HeaderPill] = []

  enum SegmentIndicator: Equatable {
    case none
    case saved
    case dirty
  }

  struct Segment: Identifiable {
    let id: AnyHashable
    var label: String
    var glyph: AgentStateIcon.Kind?
    var indicator: SegmentIndicator = .none
    var active: Bool
  }

  enum SegmentLayout {
    case equalWidth
    case leading(trailing: AnyView?)
  }

  var segments: [Segment] = []
  var segmentLayout = SegmentLayout.equalWidth
  var onTapSegment: (Int) -> Void = { _ in }

  var caption = ""
  var customBody: AnyView?
  var isCustomBodyOnly: Bool { customBody != nil && rows.isEmpty }
  private var isCombinedCustomBody: Bool { customBody != nil && !rows.isEmpty }
  var customBodyFocusesCard = false
  var sidePane: ((_ selected: Int) -> AnyView)?
  var hint = ""

  struct HintKey: Identifiable {
    var key: String
    var label: String
    var id: String { key }
  }

  var hintKeys: [HintKey] = []
  var surface: Theme.GlassLevel = .panel
  var scrimStrength: Scrim.Strength = .strong

  var fieldVisible = false
  var fieldIsFilter = false
  var rightArrowNeedsCaretAtEnd = false
  var query = ""
  var placeholder = ""
  private(set) var focusToken = 0

  func focus() { focusToken &+= 1 }

  var onTapRow: (Int) -> Void = { _ in }
  var onScrimTap: () -> Void = {}
  var onQueryChange: () -> Void = {}

  var onUp: () -> Void = {}
  var onDown: () -> Void = {}
  var onOptionUp: (() -> Bool)?
  var onOptionDown: (() -> Bool)?
  var onJumpTop: () -> Void = {}
  var onJumpBottom: () -> Void = {}
  var onActivate: () -> Void = {}
  var onLeft: () -> Void = {}
  var onRight: () -> Bool = { false }
  var onEscape: () -> Void = {}
  var onDelete: () -> Void = {}
  var onTab: () -> Bool = { false }
  var onBacktab: () -> Bool = { false }

  enum ScrollEdge: Equatable {
    case top
    case customBodyTop
    case bottom
  }

  struct ScrollEdgeRequest: Equatable {
    var edge: ScrollEdge
    var token: Int
  }

  private(set) var scrollEdgeRequest: ScrollEdgeRequest?
  private var scrollEdgeSequence = 0

  func requestScrollEdge(_ edge: ScrollEdge) {
    scrollEdgeSequence &+= 1
    scrollEdgeRequest = ScrollEdgeRequest(edge: edge, token: scrollEdgeSequence)
  }

  func clearScrollEdgeRequest() {
    scrollEdgeRequest = nil
  }

  private func clearBottomScrollEdgeRequest() {
    if let edge = scrollEdgeRequest?.edge, edge == .customBodyTop || edge == .bottom {
      scrollEdgeRequest = nil
    }
  }

  func move(_ d: Int) {
    guard d != 0 else { return }
    if isCombinedCustomBody {
      moveCombined(d)
      return
    }
    guard firstEnabledRowIndex != nil else { return }
    var i = d < 0 ? max(selected, 0) : selected
    repeat { i = (i + d + rows.count) % rows.count } while !rows[i].enabled
    selected = i
  }

  func jump(_ d: Int) {
    if isCombinedCustomBody {
      if let target = d < 0 ? firstEnabledRowIndex : lastEnabledRowIndex {
        selected = target
      }
      requestScrollEdge(d < 0 ? .top : .bottom)
      return
    }
    let i = d < 0 ? firstEnabledRowIndex : lastEnabledRowIndex
    guard let i else { return }
    selected = i
  }

  private func moveCombined(_ d: Int) {
    guard let first = firstEnabledRowIndex, let last = lastEnabledRowIndex else {
      let currentEdge = scrollEdgeRequest?.edge
      if d > 0 {
        let next: ScrollEdge =
          (currentEdge == .customBodyTop || currentEdge == .bottom) ? .bottom : .customBodyTop
        requestScrollEdge(next)
      } else {
        requestScrollEdge(currentEdge == .bottom ? .customBodyTop : .top)
      }
      return
    }

    let currentEdge = scrollEdgeRequest?.edge
    if d > 0 {
      if selected >= last {
        selected = last
        let next: ScrollEdge =
          (currentEdge == .customBodyTop || currentEdge == .bottom) ? .bottom : .customBodyTop
        requestScrollEdge(next)
        return
      }
    } else {
      if selected >= last {
        if currentEdge == .bottom {
          requestScrollEdge(.customBodyTop)
          return
        }
        if currentEdge == .customBodyTop {
          clearScrollEdgeRequest()
          return
        }
      }
      if selected <= first {
        selected = first
        requestScrollEdge(.top)
        return
      }
    }

    var i = selected
    repeat { i = (i + d + rows.count) % rows.count } while !rows[i].enabled
    clearScrollEdgeRequest()
    selected = i
  }

  var firstEnabledRowIndex: Int? { rows.firstIndex(where: \.enabled) }

  var lastEnabledRowIndex: Int? { rows.lastIndex(where: \.enabled) }

  private var firstAutomaticRowIndex: Int? {
    rows.firstIndex { $0.enabled && !$0.needsExplicitSelection }
  }

  // 自動で選べる行が無ければ、押せない行か、行の外を指し、何も選ばない。
  var automaticSelection: Int {
    firstAutomaticRowIndex ?? rows.firstIndex { !$0.enabled } ?? -1
  }

  func clampSelection() {
    guard !rows.isEmpty else {
      place(0)
      clearBottomScrollEdgeRequest()
      return
    }
    if !rows.indices.contains(selected) {
      let nearest = selected < 0 ? 0 : rows.count - 1
      place(rows[nearest].needsExplicitSelection ? automaticSelection : nearest)
    }
    if rows.indices.contains(selected), !rows[selected].enabled,
      let first = firstAutomaticRowIndex
    {
      place(first)
    }
    if let last = lastEnabledRowIndex, selected < last {
      clearBottomScrollEdgeRequest()
    }
  }
}
