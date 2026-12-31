import GhosttyVt

extension TerminalScreen {
  func answerQueries() {
    set(GHOSTTY_TERMINAL_OPT_TERMINFO_NAME, toText: "xterm-ghostty")
    let attributes: GhosttyTerminalDeviceAttributesFn = { _, userdata, out in
      out?.pointee = TerminalScreen.from(userdata).deviceAttributes
      return true
    }
    set(GHOSTTY_TERMINAL_OPT_DEVICE_ATTRIBUTES, toFunction: attributes)
    let version: GhosttyTerminalXtversionFn = { _, userdata in
      let screen = TerminalScreen.from(userdata)
      // ghostty は、この関数が戻った後に文字列を読む。
      let reply = HeapString("ghostty \(screen.settings.ghosttyVersion)")
      screen.versionReply = reply
      return reply.value
    }
    set(GHOSTTY_TERMINAL_OPT_XTVERSION, toFunction: version)
    let size: GhosttyTerminalSizeFn = { _, userdata, out in
      let size = TerminalScreen.from(userdata).size
      out?.pointee = GhosttySizeReportSize(
        rows: size.rows, columns: size.columns, cell_width: size.cellWidth,
        cell_height: size.cellHeight)
      return true
    }
    set(GHOSTTY_TERMINAL_OPT_SIZE, toFunction: size)
    let colorScheme: GhosttyTerminalColorSchemeFn = { _, userdata, out in
      out?.pointee =
        switch TerminalScreen.from(userdata).settings.colorScheme {
        case .light: GHOSTTY_COLOR_SCHEME_LIGHT
        case .dark: GHOSTTY_COLOR_SCHEME_DARK
        }
      return true
    }
    set(GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, toFunction: colorScheme)
  }

  private var deviceAttributes: GhosttyDeviceAttributes {
    var attributes = GhosttyDeviceAttributes()
    attributes.primary.conformance_level = UInt16(GHOSTTY_DA_CONFORMANCE_LEVEL_2)
    attributes.primary.features.0 = UInt16(GHOSTTY_DA_FEATURE_ANSI_COLOR)
    attributes.primary.features.1 = UInt16(GHOSTTY_DA_FEATURE_CLIPBOARD)
    attributes.primary.num_features = settings.allowsClipboardWrite ? 2 : 1
    attributes.secondary.device_type = UInt16(GHOSTTY_DA_DEVICE_TYPE_VT220)
    attributes.secondary.firmware_version = 10
    return attributes
  }
}

final class HeapString {
  private let bytes: UnsafeMutableBufferPointer<UInt8>

  init(_ string: String) {
    bytes = .allocate(capacity: string.utf8.count)
    _ = bytes.initialize(from: string.utf8)
  }

  deinit {
    bytes.deallocate()
  }

  var value: GhosttyString {
    GhosttyString(ptr: bytes.baseAddress, len: bytes.count)
  }
}
