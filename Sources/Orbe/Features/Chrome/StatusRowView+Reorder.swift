import SwiftUI

struct DragSession {
  enum Source: Equatable {
    case tab(Int)
    case segment(Int)
  }
  let source: Source
  let start: CGPoint
  let geometry: StatusTabLayout.Geometry
  var translation: CGFloat = 0
  var dropIndex = 0
}

struct DragState {
  private(set) var session: DragSession?
  private(set) var discardedStart: CGPoint?

  mutating func track(
    source: DragSession.Source, start: CGPoint, translation: CGFloat,
    geometry: StatusTabLayout.Geometry
  ) {
    if let discardedStart {
      guard discardedStart != start else { return }
      self.discardedStart = nil
    }
    var next = session ?? DragSession(source: source, start: start, geometry: geometry)
    next.translation = translation
    next.dropIndex = StatusRowView.dropIndex(next)
    session = next
  }

  mutating func end() -> DragSession? {
    discardedStart = nil
    defer { session = nil }
    return session
  }

  mutating func discard() {
    guard let session else { return }
    discardedStart = session.start
    self.session = nil
  }
}

extension StatusRowView {
  static let caretWidth: CGFloat = 2

  func dragGesture(
    _ source: DragSession.Source, geometry: StatusTabLayout.Geometry
  ) -> some Gesture {
    DragGesture(minimumDistance: dragActivation, coordinateSpace: .global)
      .onChanged { value in
        dragState.track(
          source: source, start: value.startLocation, translation: value.translation.width,
          geometry: geometry)
      }
      .onEnded { _ in
        guard let session = dragState.end() else { return }
        switch session.source {
        case .tab(let i):
          model.onReorder(i, session.dropIndex)
        case .segment(let s):
          model.onReorderSegment(session.geometry.segments[s].range.lowerBound, session.dropIndex)
        }
      }
  }

  static func dropIndex(_ session: DragSession) -> Int {
    let geo = session.geometry
    switch session.source {
    case .tab(let i):
      let r = geo.segment(containing: i).range
      let pointer = geo.cells[i].midX + session.translation
      return r.lowerBound + r.filter { geo.cells[$0].midX < pointer }.count
    case .segment(let s):
      let pointer = geo.segments[s].midX + session.translation
      let side = geo.side(ofSegment: s)
      let passed = side.last { $0.midX < pointer }
      return passed?.range.upperBound ?? side[side.startIndex].range.lowerBound
    }
  }

  static func cellOffset(_ session: DragSession) -> CGFloat {
    guard case .tab(let i) = session.source else { return 0 }
    let geo = session.geometry
    let seg = geo.segment(containing: i)
    let first = geo.cells[seg.range.lowerBound]
    let last = geo.cells[seg.range.upperBound - 1]
    let cell = geo.cells[i]
    return min(max(session.translation, first.x - cell.x), last.maxX - cell.maxX)
  }

  static func insertionCaretX(_ session: DragSession) -> CGFloat {
    let geo = session.geometry
    let j = session.dropIndex
    let line: CGFloat
    switch session.source {
    case .tab(let i):
      let seg = geo.segment(containing: i)
      line = j < seg.range.upperBound ? geo.cells[j].x : seg.cellsMaxX
    case .segment(let s):
      let side = geo.side(ofSegment: s)
      if let next = side.first(where: { $0.range.lowerBound == j }) {
        line = next.x - Chrome.tabGap / 2
      } else {
        line = side[side.endIndex - 1].maxX + Chrome.tabGap / 2
      }
    }
    return min(max(0, line - caretWidth / 2), geo.width - caretWidth)
  }
}
