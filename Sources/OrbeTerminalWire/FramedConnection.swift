import Foundation

public final class FramedConnection: @unchecked Sendable {
  private let descriptor: Int32
  private let receiveQueue: DispatchQueue
  private let sendQueue: DispatchQueue
  private let frameReader = FrameReader()
  private let openEnds = DispatchGroup()
  private var reader: DispatchSourceRead?
  private var writer: DispatchSourceWrite?
  private var unsent: [Frame] = []
  private var sending: ArraySlice<UInt8> = []
  private var canSend = true
  private var closesWhenSent = false
  private var isClosed = false
  private var onFrame: (@Sendable (Frame) -> Void)?
  private var onDrain: (@Sendable () -> Void)?

  public init(descriptor: Int32, receiveQueue: DispatchQueue, sendQueue: DispatchQueue) {
    self.descriptor = descriptor
    self.receiveQueue = receiveQueue
    self.sendQueue = sendQueue
    _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
  }

  public func begin(
    onFrame: @escaping @Sendable (Frame) -> Void, onDrain: @escaping @Sendable () -> Void = {},
    onClose: @escaping @Sendable () -> Void
  ) {
    self.onFrame = onFrame
    self.onDrain = onDrain
    openEnds.enter()
    let reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: receiveQueue)
    self.reader = reader
    reader.setEventHandler { [self] in receive() }
    reader.setCancelHandler { [self] in
      self.onFrame = nil
      openEnds.leave()
    }
    openEnds.enter()
    openEnds.notify(queue: receiveQueue) { [descriptor] in
      Darwin.close(descriptor)
      onClose()
    }
    reader.resume()
  }

  public func send(_ frames: [Frame]) {
    sendQueue.async { [self] in
      guard canSend else { return }
      unsent += frames
      if writer == nil { flush() }
    }
  }

  public func close() {
    reader?.cancel()
    sendQueue.async { [self] in
      guard !isClosed else { return }
      isClosed = true
      stopSending()
      shutdown(descriptor, SHUT_RDWR)
      onDrain = nil
      openEnds.leave()
    }
  }

  public func closeAfterSending(completion: @escaping @Sendable () -> Void) {
    openEnds.notify(queue: receiveQueue, execute: completion)
    sendQueue.async { [self] in
      canSend = false
      closesWhenSent = true
      if writer == nil { close() }
    }
  }

  // receiveQueue の上で呼ぶ。止めている間は、相手が閉じても、こちらは閉じない。
  public func suspendReceiving() -> Bool {
    guard let reader, !reader.isCancelled else { return false }
    reader.suspend()
    return true
  }

  public func resumeReceiving() {
    reader?.resume()
  }

  private func receive() {
    let count = frameReader.fill(from: descriptor)
    guard count > 0 else {
      if count == 0 || (errno != EAGAIN && errno != EINTR) { close() }
      return
    }
    do {
      while reader?.isCancelled == false, let frame = try frameReader.next() { onFrame?(frame) }
    } catch {
      close()
    }
  }

  private func flush() {
    while takeNextFrame() {
      let count = sending.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
      if count > 0 {
        sending.removeFirst(count)
      } else if errno == EAGAIN {
        return waitUntilWritable()
      } else if errno != EINTR {
        // 相手が閉じていても、閉じる前に送ったものは受け取れるので、受け取る側は終わりまで読む。
        stopSending()
        shutdown(descriptor, SHUT_WR)
      }
    }
    writer?.cancel()
    writer = nil
    if closesWhenSent { close() } else if canSend { onDrain?() }
  }

  private func takeNextFrame() -> Bool {
    if sending.isEmpty, !unsent.isEmpty { sending = unsent.removeFirst().encoded[...] }
    return !sending.isEmpty
  }

  private func waitUntilWritable() {
    guard writer == nil else { return }
    let writer = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: sendQueue)
    self.writer = writer
    openEnds.enter()
    writer.setEventHandler { [self] in flush() }
    writer.setCancelHandler { [openEnds] in openEnds.leave() }
    writer.resume()
  }

  private func stopSending() {
    canSend = false
    unsent = []
    sending = []
    writer?.cancel()
    writer = nil
  }
}
