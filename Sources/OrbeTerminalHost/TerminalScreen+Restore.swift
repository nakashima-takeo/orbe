import Foundation
import GhosttyVt
import OrbeTerminalCore

extension TerminalScreen {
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
      size: handover.size, launchSettings: handover.launchSettings, settings: handover.settings,
      workingDirectory: nil)
    if let output {
      // 書き出しは、点滅していることを mode 12 で表す。無視する設定のまま読むと、プログラムが始めた点滅が戻らない。
      set(GHOSTTY_TERMINAL_OPT_CURSOR_BLINK_IGNORE_MODE, to: false)
      output.withUnsafeBytes(process)
      applyPermissions(handover.settings)
    }
    setWorkingDirectory(handover.workingDirectory)
    if handover.isTitleSetByProgram, let title = handover.title {
      set(GHOSTTY_TERMINAL_OPT_TITLE, toText: title)
    }
    title = TerminalTitle(isSetByProgram: handover.isTitleSetByProgram)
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

  func encoded(as encoding: ScreenEncoding) -> [UInt8]? {
    switch encoding {
    case .snapshot: snapshot
    case .vt: vtSequences
    }
  }

  private var snapshot: [UInt8]? {
    allocated { ghostty_snapshot_encode_alloc(terminal, nil, $0, $1) }
  }

  private var vtSequences: [UInt8]? {
    guard let unfinished = unfinishedSequence else { return nil }
    var options = GhosttyFormatterTerminalOptions.sized
    options.emit = GHOSTTY_FORMATTER_FORMAT_VT
    options.unwrap = true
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
    guard let screen = formatted(options), let cursorStyle = cursorStyleSequence else { return nil }
    return Array("\u{1b}c".utf8) + screen + cursorStyle + unfinished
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
