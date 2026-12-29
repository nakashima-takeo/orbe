import AppKit

struct ScrollbarState {
  let total: Int
  let offset: Int
  let len: Int
}

extension SurfaceView {
  func updateCellSize(_ pixelSize: CGSize) {
    let scale = backingScale
    cellSize = CGSize(width: pixelSize.width / scale, height: pixelSize.height / scale)
    onScrollbarUpdate?()
  }

  func updateScrollbar(_ state: ScrollbarState) {
    if let old = scrollbar, old.offset != state.offset || old.len != state.len {
      clearHoveredLink()
    }
    scrollbar = state
    onScrollbarUpdate?()
  }
}
