import Darwin
import Foundation

final class SocketChannel: ControlChannel {
  private static let maxOutBytes = 8 << 20

  private let fd: Int32
  private let queue: DispatchQueue
  private weak var owner: (any ControlChannelOwner)?
  private var readSource: DispatchSourceRead?
  private var writeSource: DispatchSourceWrite?
  private var writeSourceActive = false
  private var outBuffer = Data()
  private var outStart = 0
  private var closesWhenDelivered = false
  private var closed = false

  init?(fd: Int32, queue: DispatchQueue) {
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
      Darwin.close(fd)
      return nil
    }
    self.fd = fd
    self.queue = queue
  }

  var isDelivered: Bool { outBuffer.isEmpty }

  func open(for owner: any ControlChannelOwner) {
    self.owner = owner
    let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    s.setEventHandler { [weak self] in self?.readAvailable() }
    s.setCancelHandler { [fd] in Darwin.close(fd) }
    readSource = s
    s.resume()
  }

  func send(_ bytes: Data) {
    guard !closed else { return }
    if outBuffer.count - outStart + bytes.count > Self.maxOutBytes {
      fail()
      return
    }
    outBuffer.append(bytes)
    flush()
  }

  func close() {
    guard !closed else { return }
    closed = true
    if let w = writeSource {
      if !writeSourceActive { w.resume() }
      w.cancel()
      writeSource = nil
      writeSourceActive = false
    }
    readSource?.cancel()
    readSource = nil
    outBuffer.removeAll(keepingCapacity: false)
    outStart = 0
  }

  func closeAfterDelivery() {
    closesWhenDelivered = true
    if isDelivered { fail() }
  }

  private func fail() {
    close()
    owner?.channelDidClose()
  }

  private func readAvailable() {
    var tmp = [UInt8](repeating: 0, count: 4096)
    while true {
      let n = read(fd, &tmp, tmp.count)
      if n > 0 {
        owner?.channelDidReceive(Data(tmp[0..<n]), validUntil: nil)
        if closed { return }
        continue
      }
      if n == 0 {
        fail()
        return
      }
      if errno == EINTR { continue }
      if errno == EAGAIN || errno == EWOULDBLOCK { return }
      fail()
      return
    }
  }

  private func flush() {
    while outStart < outBuffer.count {
      let n = outBuffer.withUnsafeBytes { raw -> Int in
        let base = raw.bindMemory(to: UInt8.self).baseAddress!
        return Darwin.write(fd, base + outStart, outBuffer.count - outStart)
      }
      if n > 0 {
        outStart += n
        continue
      }
      if n < 0 && errno == EINTR { continue }
      if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
        if outStart >= outBuffer.count - outStart {
          outBuffer.removeSubrange(outBuffer.startIndex..<(outBuffer.startIndex + outStart))
          outStart = 0
        }
        resumeWriteSource()
        return
      }
      fail()
      return
    }
    outBuffer.removeAll(keepingCapacity: false)
    outStart = 0
    suspendWriteSource()
    if closesWhenDelivered { return fail() }
    owner?.channelDidDeliver()
  }

  private func resumeWriteSource() {
    if writeSource == nil {
      let w = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
      w.setEventHandler { [weak self] in self?.flush() }
      writeSource = w
    }
    if !writeSourceActive {
      writeSource?.resume()
      writeSourceActive = true
    }
  }

  private func suspendWriteSource() {
    if writeSourceActive {
      writeSource?.suspend()
      writeSourceActive = false
    }
  }
}
