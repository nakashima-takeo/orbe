import Foundation
import GhosttyKit
import OrbeTerminalCore

// 見ているだけの間の surface。桁と行を端末に合わせ、余りは余白として残す。
struct SurfaceViewing {
  enum FontSize {
    case configured
    case adjusted(Float)
  }

  fileprivate(set) var columns: UInt16
  fileprivate(set) var rows: UInt16
  fileprivate(set) var width: UInt32
  fileprivate(set) var height: UInt32
  fileprivate let usualFontSize: FontSize
  fileprivate var fitted: TerminalSize
}

extension GhosttySurface {
  private static let smallestFontSize: Float = 1
  private static let fontSizeStepsPerPoint: Float = 4

  var isViewOnly: Bool { viewing != nil }

  // 余白を除いた、左上からの大きさ。余白が無ければ nil。
  var sizeInsideMargin: CGSize? {
    guard isViewOnly else { return nil }
    let size = ghostty_surface_size(ptr)
    let scale = view.backingScale
    return CGSize(width: CGFloat(size.width_px) / scale, height: CGFloat(size.height_px) / scale)
  }

  func view(columns: UInt16, rows: UInt16) {
    guard let ptr else { return }
    if viewing == nil {
      let size = ghostty_surface_size(ptr)
      viewing = SurfaceViewing(
        columns: columns, rows: rows, width: size.width_px, height: size.height_px,
        usualFontSize: fontSize, fitted: gridSize)
      Ghostty.shared.updateConfig(of: ptr)
      syncFocus()
    }
    viewing?.columns = columns
    viewing?.rows = rows
    if viewing?.isFitted(gridSize) != true { refit() }
  }

  func endViewing() {
    guard let ptr, viewing != nil else { return }
    screen.fit {
      restoreUsualSize()
      return gridSize
    }
    viewing = nil
    Ghostty.shared.updateConfig(of: ptr)
    syncFocus()
    reportSize()
  }

  // 中クリックの貼り付けは引き継ぐ。プログラムが求めた読み取りは引き継がない。
  func completeClipboardRead(_ complete: () -> Void) {
    if isHandlingMouseButton { screen.writingTypedInput(complete) } else { complete() }
  }

  func changeFontSize(_ action: String) {
    if !isViewOnly { performBinding(action) }
  }

  // 文字の大きさは、利用者のキー割り当てと設定の読み直しでも変わる。
  func cellSizeDidChange() {
    guard let viewing, viewing.fitted != gridSize else { return }
    refit()
  }

  func configDidChange() {
    guard let ptr, isViewOnly else { return }
    Ghostty.shared.updateConfig(of: ptr)
    refit()
  }

  func fitView(width: UInt32, height: UInt32, scale: Double) {
    guard let ptr, let previous = viewing else { return }
    viewing?.width = width
    viewing?.height = height
    let isResized = (previous.width, previous.height) != (width, height)
    if isResized, screen.isControlVacant {
      ghostty_surface_set_content_scale(ptr, scale, scale)
      return reclaimVacantControl()
    }
    screen.fit {
      ghostty_surface_set_content_scale(ptr, scale, scale)
      if isResized || gridSize != previous.fitted { fitToTerminal() }
      return gridSize
    }
  }

  // 端末ホストは、操作中の側がいない間に届いた主の画面の大きさで、主の画面を操作中にする。
  func reclaimVacantControl() {
    guard isViewOnly, screen.isControlVacant else { return }
    screen.fit(reclaimsControl: true) {
      restoreUsualSize()
      viewing?.fitted = gridSize
      return gridSize
    }
  }

  // 操作を取り戻している間は、ふだんの大きさを保つ。取り戻す前に届いた知らせは、後から反映される。
  private func refit() {
    guard !screen.isReclaimingControl else { return }
    screen.fit {
      fitToTerminal()
      return gridSize
    }
  }

  private func restoreUsualSize() {
    guard let viewing else { return }
    switch viewing.usualFontSize {
    case .configured: perform("reset_font_size")
    case .adjusted(let points): setFontSize(points)
    }
    ghostty_surface_set_size(ptr, viewing.width, viewing.height)
  }

  // 桁と行が足りる最大の文字の大きさにして、余った桁と行の分だけ狭くする。
  private func fitToTerminal() {
    guard let viewing else { return }
    ghostty_surface_set_size(ptr, viewing.width, viewing.height)
    setLargestFontSize(for: viewing)
    let size = gridSize
    ghostty_surface_set_size(
      ptr,
      Self.narrowed(viewing.width, by: size.columns, over: viewing.columns, size.cellWidth),
      Self.narrowed(viewing.height, by: size.rows, over: viewing.rows, size.cellHeight))
    self.viewing?.fitted = gridSize
  }

  private func setLargestFontSize(for viewing: SurfaceViewing) {
    let usual = usualFontSize(of: viewing)
    setFontSize(usual)
    guard !viewing.hasRoom(in: gridSize) else { return }
    var fitting = Int(Self.smallestFontSize * Self.fontSizeStepsPerPoint)
    var tooLarge = Int((usual * Self.fontSizeStepsPerPoint).rounded(.up))
    while tooLarge - fitting > 1 {
      let middle = (fitting + tooLarge) / 2
      setFontSize(Float(middle) / Self.fontSizeStepsPerPoint)
      if viewing.hasRoom(in: gridSize) { fitting = middle } else { tooLarge = middle }
    }
    setFontSize(Float(fitting) / Self.fontSizeStepsPerPoint)
  }

  private func setFontSize(_ points: Float) { perform("set_font_size:\(points)") }

  private func usualFontSize(of viewing: SurfaceViewing) -> Float {
    switch viewing.usualFontSize {
    case .configured: Ghostty.shared.configuredFontSize
    case .adjusted(let points): points
    }
  }

  private var fontSize: SurfaceViewing.FontSize {
    let points = ghostty_surface_inherited_config(ptr, GHOSTTY_SURFACE_CONTEXT_WINDOW).font_size
    return points == 0 || points == Ghostty.shared.configuredFontSize
      ? .configured : .adjusted(points)
  }

  private static func narrowed(
    _ pixels: UInt32, by count: UInt16, over needed: UInt16, _ cell: UInt32
  ) -> UInt32 {
    UInt32(max(1, Int(pixels) - (Int(count) - Int(needed)) * Int(cell)))
  }
}

extension SurfaceViewing {
  fileprivate func hasRoom(in size: TerminalSize) -> Bool {
    size.columns >= columns && size.rows >= rows
  }

  fileprivate func isFitted(_ size: TerminalSize) -> Bool {
    size == fitted && (size.columns, size.rows) == (columns, rows)
  }
}

extension TerminalInputQueue.ScreenInput {
  var isKeystroke: Bool {
    switch self {
    case .text: true
    case .key(let key, let action, _): action != GHOSTTY_ACTION_RELEASE && !key.isModifierOnly
    case .binding: false
    }
  }
}
