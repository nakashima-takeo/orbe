import Foundation
import GhosttyVt
import OrbeTerminalCore

extension TerminalScreen {
  struct Copy {
    let bytes: [UInt8]
    let historyRows: Int
  }

  convenience init(restoring handover: TerminalHandover) throws {
    let output: Data?
    switch handover.screen {
    case .copied(.snapshot, let snapshot):
      self.init(
        try Self.decode(snapshot, imageStorageLimit: handover.settings.imageStorageLimit),
        size: handover.size, launchSettings: handover.launchSettings, settings: handover.settings)
      title = TerminalTitle(isSetByProgram: handover.isTitleSetByProgram)
      return
    case .copied(.vt, let sequences): output = sequences
    case .unreadable: throw Failure(result: GHOSTTY_INVALID_VALUE)
    case nil: output = nil
    }
    try self.init(
      reading: output, size: handover.size, launchSettings: handover.launchSettings,
      settings: handover.settings, shownTitle: handover.title,
      isTitleSetByProgram: handover.isTitleSetByProgram,
      workingDirectory: handover.workingDirectory)
  }

  private convenience init(
    reading output: Data?, size: TerminalSize, launchSettings: TerminalLaunchSettings,
    settings: TerminalSettings, shownTitle: String?, isTitleSetByProgram: Bool,
    workingDirectory: String
  ) throws(Failure) {
    try self.init(
      size: size, launchSettings: launchSettings, settings: settings, workingDirectory: nil)
    output?.withUnsafeBytes(process)
    setWorkingDirectory(workingDirectory)
    if isTitleSetByProgram, let shownTitle { set(GHOSTTY_TERMINAL_OPT_TITLE, toText: shownTitle) }
    title = TerminalTitle(isSetByProgram: isTitleSetByProgram)
  }

  func withoutContent(shownTitle: String?, workingDirectory: String) -> TerminalScreen? {
    guard let sequences = vtSequences(omitsContent: true) else { return nil }
    return try? TerminalScreen(
      reading: Data(sequences), size: size, launchSettings: launchSettings, settings: settings,
      shownTitle: shownTitle, isTitleSetByProgram: title.isSetByProgram,
      workingDirectory: workingDirectory)
  }

  private static func decode(
    _ snapshot: Data, imageStorageLimit: UInt64
  ) throws -> GhosttyTerminal {
    try snapshot.withUnsafeBytes { bytes in
      let bytes = bytes.bindMemory(to: UInt8.self)
      var decoder: GhosttySnapshotDecoder?
      try check(ghostty_snapshot_decoder_new_buf(nil, &decoder, bytes.baseAddress, bytes.count))
      defer { ghostty_snapshot_decoder_free(decoder) }
      func set<Value: BitwiseCopyable>(
        _ option: GhosttySnapshotDecoderOption, to value: Value
      ) throws(Failure) {
        try check(
          withUnsafePointer(to: value) { ghostty_snapshot_decoder_set(decoder, option, $0) })
      }
      try set(
        GHOSTTY_SNAPSHOT_DECODER_OPT_MAX_CONTINUATION_BYTES, to: Self.unfinishedSequenceLimit)
      try set(GHOSTTY_SNAPSHOT_DECODER_OPT_RETAIN_CONTINUATION, to: true)
      try set(GHOSTTY_SNAPSHOT_DECODER_OPT_KITTY_IMAGE_STORAGE_LIMIT, to: imageStorageLimit)
      var terminal: GhosttyTerminal?
      let result = ghostty_snapshot_decoder_decode(decoder, &terminal)
      guard result == GHOSTTY_SUCCESS, let terminal else { throw Failure(result: result) }
      return terminal
    }
  }

  private static func check(_ result: GhosttyResult) throws(Failure) {
    guard result == GHOSTTY_SUCCESS else { throw Failure(result: result) }
  }

  // 記録の上限を超える制御シーケンスの途中では、画面を書き出せない。
  var isEncodable: Bool {
    var size = 0
    return ghostty_terminal_continuation_buf(terminal, nil, 0, &size) != GHOSTTY_INVALID_VALUE
  }

  func encoded(as encoding: ScreenEncoding) -> [UInt8]? {
    copy(as: encoding, historyRows: nil)?.bytes
  }

  func copy(as encoding: ScreenEncoding, historyRows: Int?) -> Copy? {
    switch encoding {
    case .snapshot: snapshot.map { Copy(bytes: $0, historyRows: self.historyRows) }
    case .vt:
      vtSequences(omitsContent: false, historyRows: historyRows).map {
        Copy(bytes: $0, historyRows: min(historyRows ?? .max, self.historyRows))
      }
    }
  }

  func vtCopy(historyRows: Int?, upTo limit: Int) -> Copy? {
    var rows = min(historyRows ?? .max, self.historyRows)
    while let copy = copy(as: .vt, historyRows: rows) {
      if copy.bytes.count <= limit || rows == 0 { return copy }
      rows /= 2
    }
    return nil
  }

  private var snapshot: [UInt8]? {
    allocated { ghostty_snapshot_encode_alloc(terminal, nil, $0, $1) }
  }

  private func vtSequences(omitsContent: Bool, historyRows: Int? = nil) -> [UInt8]? {
    guard let unfinished = unfinishedSequence else { return nil }
    var options = GhosttyFormatterTerminalOptions.sized
    options.emit = GHOSTTY_FORMATTER_FORMAT_VT
    options.unwrap = true
    options.omit_content = omitsContent
    options.extra.modes = true
    options.extra.scrolling_region = true
    options.extra.tabstops = true
    options.extra.pwd = true
    options.extra.keyboard = true
    options.extra.screen.cursor = true
    options.extra.screen.style = true
    options.extra.screen.hyperlink = true
    options.extra.screen.protection = true
    options.extra.screen.kitty_keyboard = true
    options.extra.screen.charsets = true
    guard let screen = formatted(options, historyRows: historyRows),
      let cursorStyle = cursorStyleSequence
    else { return nil }
    // 受け取る側が制御シーケンスの途中だと、ESC は、それを終わらせて実行させる。先に取り消す。
    return Array("\u{18}\u{1b}c".utf8) + colorSequences + screen + cursorStyle + unfinished
  }

  private var colorSequences: [UInt8] {
    // 文字・背景・カーソルの色は、端末を初期化しても既定に戻らない。
    let dynamicColors = [
      (10, GHOSTTY_TERMINAL_DATA_COLOR_FOREGROUND, GHOSTTY_TERMINAL_DATA_COLOR_FOREGROUND_DEFAULT),
      (11, GHOSTTY_TERMINAL_DATA_COLOR_BACKGROUND, GHOSTTY_TERMINAL_DATA_COLOR_BACKGROUND_DEFAULT),
      (12, GHOSTTY_TERMINAL_DATA_COLOR_CURSOR, GHOSTTY_TERMINAL_DATA_COLOR_CURSOR_DEFAULT),
    ].map { code, current, initial in
      let color = colors(current, count: 1)
      return color == colors(initial, count: 1) ? "1\(code)" : "\(code);\(color.joined())"
    }
    let palette = zip(
      colors(GHOSTTY_TERMINAL_DATA_COLOR_PALETTE, count: TerminalSettings.paletteCount),
      colors(GHOSTTY_TERMINAL_DATA_COLOR_PALETTE_DEFAULT, count: TerminalSettings.paletteCount)
    ).enumerated().compactMap { index, color in
      color.0 == color.1 ? nil : "4;\(index);\(color.0)"
    }
    return Array((dynamicColors + palette).map { "\u{1b}]\($0)\u{1b}\\" }.joined().utf8)
  }

  private func colors(_ data: GhosttyTerminalData, count: Int) -> [String] {
    var colors = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: count)
    guard ghostty_terminal_get(terminal, data, &colors) == GHOSTTY_SUCCESS else { return [] }
    return colors.map { String(format: "#%02x%02x%02x", $0.r, $0.g, $0.b) }
  }

  private var cursorStyleSequence: [UInt8]? {
    var state: GhosttyRenderState?
    guard ghostty_render_state_new(nil, &state) == GHOSTTY_SUCCESS else { return nil }
    defer { ghostty_render_state_free(state) }
    guard ghostty_render_state_update(state, terminal) == GHOSTTY_SUCCESS else { return nil }
    var style = GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_BLOCK
    var isBlinking = false
    ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR_VISUAL_STYLE, &style)
    ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR_BLINKING, &isBlinking)
    // 既定の形まで指定すると、後から設定を変えても、画面側のカーソルが変わらなくなる。
    if style == .init(settings.cursorStyle), isBlinking == settings.blinksCursor { return [] }
    let steady: Int? =
      switch style {
      case GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_BLOCK: 2
      case GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_UNDERLINE: 4
      case GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_BAR: 6
      default: nil
      }
    return steady.map { Array("\u{1b}[\(isBlinking ? $0 - 1 : $0) q".utf8) } ?? []
  }

  var unfinishedSequence: [UInt8]? {
    allocated { ghostty_terminal_continuation_alloc(terminal, nil, $0, $1) }
  }
}

extension GhosttyRenderStateCursorVisualStyle {
  fileprivate init(_ style: TerminalSettings.CursorStyle) {
    self =
      switch style {
      case .bar: GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_BAR
      case .block: GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_BLOCK
      case .underline: GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_UNDERLINE
      case .hollowBlock: GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_BLOCK_HOLLOW
      }
  }
}
