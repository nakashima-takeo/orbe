import GhosttyVt

extension TerminalScreen {
  enum Receiving {
    case text
    case control
    case filePath
    case otherContent

    init(_ unfinishedSequence: [UInt8]?) {
      guard let unfinishedSequence, unfinishedSequence.first == 0x1B,
        let introducer = unfinishedSequence.dropFirst().first,
        "_X^".utf8.contains(introducer)
      else {
        self = .text
        return
      }
      self =
        unfinishedSequence.contains(UInt8(ascii: ";"))
        ? Self.content(of: unfinishedSequence) : .control
    }

    static func content(of unfinishedSequence: [UInt8]?) -> Receiving {
      unfinishedSequence.flatMap(FileImage.init) == nil ? .otherContent : .filePath
    }
  }

  private static let invalidation = Array(";!".utf8)

  func process(_ output: UnsafeRawBufferPointer) {
    guard let onOutput else {
      write(output[...])
      return
    }
    var position = 0
    var sent = 0
    func send(upTo end: Int) {
      if sent < end { onOutput(UnsafeRawBufferPointer(rebasing: output[sent..<end])) }
      sent = end
    }
    while position < output.count {
      switch receiving {
      case .text:
        let stop = write(output[position...], until: GHOSTTY_TERMINAL_BOUNDARY_APC_START)
        position += stop.consumed
        if stop.reached != 0 { receiving = .control }
      case .control:
        position += write(
          output[position...].prefix { Self.isContent($0) && $0 != UInt8(ascii: ";") })
        if position < output.count { receiving = .content(of: unfinishedSequence) }
      case .otherContent:
        let stop = write(output[position...], until: GHOSTTY_TERMINAL_BOUNDARY_APC_END)
        position += stop.consumed
        guard stop.reached != 0 else { break }
        receiving = .text
        if stop.isCancellation {
          send(upTo: position - 1)
          Self.invalidation.withUnsafeBytes(onOutput)
        }
      case .filePath:
        position += write(output[position...].prefix(while: Self.isContent))
        guard position < output.count else { break }
        send(upTo: position)
        finishFileImage(output[position...position], sendingTo: onOutput)
        position += 1
      }
    }
    send(upTo: output.count)
  }

  private func finishFileImage(
    _ terminator: Slice<UnsafeRawBufferPointer>, sendingTo send: FileImage.Send
  ) {
    let image = unfinishedSequence.flatMap(FileImage.init)
    // 画像が無効なときと、指示が取り消されたときは、ghostty も開かない。
    let isExecuted = settings.imageStorageLimit > 0 && terminator.allSatisfy(Self.isTerminator)
    let file = isExecuted ? image?.open() : nil
    let generation = imageGeneration
    let (stop, events) = holdingEvents {
      write(terminator, until: GHOSTTY_TERMINAL_BOUNDARY_APC_END)
    }
    guard stop.reached != 0 else { return }
    receiving = .text
    Self.invalidation.withUnsafeBytes(send)
    if let image, !stop.isCancellation {
      image.sendFailure(to: send)
      if let file, imageGeneration != generation, image.id == 0 || hasImage(image.id) {
        image.sendContents(of: file, to: send)
      }
    }
    events.forEach { onEvent?($0) }
  }

  private func holdingEvents<Result>(_ body: () -> Result) -> (Result, [Event]) {
    let deliver = onEvent
    defer { onEvent = deliver }
    var events: [Event] = []
    onEvent = { events.append($0) }
    let result = body()
    return (result, events)
  }

  @discardableResult
  private func write(_ bytes: Slice<UnsafeRawBufferPointer>) -> Int {
    let bytes = UnsafeRawBufferPointer(rebasing: bytes).bindMemory(to: UInt8.self)
    ghostty_terminal_vt_write(terminal, bytes.baseAddress, bytes.count)
    return bytes.count
  }

  private func write(
    _ bytes: Slice<UnsafeRawBufferPointer>, until boundary: GhosttyTerminalBoundary
  ) -> GhosttyTerminalWriteStop {
    let bytes = UnsafeRawBufferPointer(rebasing: bytes).bindMemory(to: UInt8.self)
    var stop = GhosttyTerminalWriteStop()
    stop.size = MemoryLayout<GhosttyTerminalWriteStop>.size
    ghostty_terminal_vt_write_until(
      terminal, bytes.baseAddress, bytes.count, UInt32(boundary.rawValue), &stop)
    return stop
  }

  // 0x98・0x9E・0x9F は、ほかの制御シーケンスの途中では新しい文字列を始めるが、APC の途中では読み飛ばされる。
  private static func isContent(_ byte: UInt8) -> Bool {
    switch byte {
    case 0x98, 0x9E, 0x9F: true
    case 0x18, 0x1A, 0x1B, 0x80...0x9F: false
    default: true
    }
  }

  private static func isTerminator(_ byte: UInt8) -> Bool { byte == 0x1B || byte == 0x9C }

  private var imageGeneration: UInt64 {
    var generation: UInt64 = 0
    ghostty_kitty_graphics_get(images, GHOSTTY_KITTY_GRAPHICS_DATA_GENERATION, &generation)
    return generation
  }

  private func hasImage(_ id: UInt32) -> Bool {
    ghostty_kitty_graphics_image(images, id) != nil
  }

  private var images: GhosttyKittyGraphics? {
    var images: GhosttyKittyGraphics?
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, &images)
    return images
  }
}

extension GhosttyTerminalWriteStop {
  fileprivate var isCancellation: Bool {
    end == GHOSTTY_TERMINAL_STRING_END_CANCELLED || end == GHOSTTY_TERMINAL_STRING_END_ABORTED
  }
}
