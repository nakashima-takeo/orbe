import Darwin
import Foundation

/// `HarnessMCPServer` の 1 クライアント接続。half-close 時の進行中応答 drain と即時切断を管理する。
final class HarnessMCPConnection: Hashable, @unchecked Sendable {
  static let maxLineBytes = 16 << 20
  static let maxOutBytes = 16 << 20
  private static let readChunkBytes = 64 * 1024

  private struct InFlightCall {
    let token: UInt64
    let task: Task<Void, Never>
  }

  private let fd: Int32
  private let registry: HarnessMCPToolRegistry
  private let queue: DispatchQueue
  private let onDisconnect: (HarnessMCPConnection) -> Void

  private var readSource: DispatchSourceRead?
  private var readSourceActive = false
  private var writeSource: DispatchSourceWrite?
  private var writeSourceActive = false
  private var readEOF = false
  private var closed = false
  private var framer = LineFramer(maxLineBytes: maxLineBytes)
  private var outBuffer = Data()
  private var outStart = 0
  private var inFlight: [HarnessJSONRPCID: InFlightCall] = [:]
  private var nextCallToken: UInt64 = 1

  init(
    fd: Int32,
    registry: HarnessMCPToolRegistry,
    queue: DispatchQueue,
    onDisconnect: @escaping (HarnessMCPConnection) -> Void
  ) {
    self.fd = fd
    self.registry = registry
    self.queue = queue
    self.onDisconnect = onDisconnect
  }

  func resume() {
    dispatchPrecondition(condition: .onQueue(queue))
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler { [weak self] in self?.readAvailable() }
    // fd の close は readSource の cancelHandler のみで行う（writeSource との二重 close を防ぐ）。
    source.setCancelHandler { [fd] in Darwin.close(fd) }
    readSource = source
    readSourceActive = true
    source.resume()
  }

  func close() {
    dispatchPrecondition(condition: .onQueue(queue))
    guard !closed else { return }
    closed = true
    let activeCalls = inFlight
    inFlight.removeAll()
    for call in activeCalls.values { call.task.cancel() }
    if let source = writeSource {
      if !writeSourceActive { source.resume() }
      source.cancel()
      writeSource = nil
      writeSourceActive = false
    }
    if let source = readSource {
      if !readSourceActive { source.resume() }
      source.cancel()
      readSource = nil
      readSourceActive = false
    }
    outBuffer.removeAll(keepingCapacity: false)
    outStart = 0
    onDisconnect(self)
  }

  private func closeIfDrained() {
    if readEOF, inFlight.isEmpty, outStart >= outBuffer.count {
      close()
    }
  }

  private func readAvailable() {
    var buffer = [UInt8](repeating: 0, count: Self.readChunkBytes)
    while true {
      let n = Darwin.read(fd, &buffer, buffer.count)
      if n > 0 {
        switch framer.feed(Data(buffer[0..<n])) {
        case .overflow:
          close()
          return
        case .lines(let lines):
          for line in lines {
            if line.count > Self.maxLineBytes {
              close()
              return
            }
            handleLine(line)
            if closed { return }
          }
        }
        continue
      }
      if n == 0 {
        readEOF = true
        if readSourceActive {
          readSource?.suspend()
          readSourceActive = false
        }
        closeIfDrained()
        return
      }
      if errno == EINTR { continue }
      if errno == EAGAIN || errno == EWOULDBLOCK { return }
      close()
      return
    }
  }

  private func handleLine(_ line: Data) {
    if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) { return }
    guard let value = HarnessJSONValue.parse(line: line) else {
      sendError(id: .null, code: -32700, message: "parse error")
      return
    }
    guard case .object(let obj) = value, let method = obj["method"]?.stringValue else {
      sendError(id: value["id"] ?? .null, code: -32600, message: "invalid request")
      return
    }
    let rawId = obj["id"]
    switch method {
    case "initialize":
      guard let rawId else { return }
      let version = obj["params"]?["protocolVersion"]?.stringValue ?? "2025-06-18"
      sendResult(
        id: rawId,
        result: .object([
          "protocolVersion": .string(version),
          "capabilities": .object(["tools": .object([:])]),
          "serverInfo": .object([
            "name": .string(HarnessMCPServer.serverName),
            "version": .string("0.1.0"),
          ]),
        ])
      )
    case "notifications/initialized":
      return
    case "notifications/cancelled":
      handleCancelNotification(params: obj["params"])
    case "ping":
      if let rawId { sendResult(id: rawId, result: .object([:])) }
    case "tools/list":
      guard let rawId else { return }
      sendResult(id: rawId, result: .object(["tools": .array(registry.toolDefinitions)]))
    case "tools/call":
      guard let rawId else { return }
      handleToolCall(rawId: rawId, params: obj["params"])
    default:
      if let rawId { sendError(id: rawId, code: -32601, message: "method not found: \(method)") }
    }
  }

  private func handleCancelNotification(params: HarnessJSONValue?) {
    guard let requestId = HarnessJSONRPCID(params?["requestId"]),
      let entry = inFlight.removeValue(forKey: requestId)
    else {
      return
    }
    entry.task.cancel()
    closeIfDrained()
  }

  private func handleToolCall(rawId: HarnessJSONValue, params: HarnessJSONValue?) {
    guard let callId = HarnessJSONRPCID(rawId) else {
      sendError(id: rawId, code: -32600, message: "invalid request id")
      return
    }
    switch registry.prepareCall(params: params) {
    case .protocolError(let message):
      sendError(id: rawId, code: -32602, message: message)
    case .toolError(let message):
      sendResult(id: rawId, result: Self.toolErrorPayload(message))
    case .invoke(let invoke):
      if let previous = inFlight.removeValue(forKey: callId) {
        previous.task.cancel()
      }
      let token = nextCallToken
      nextCallToken &+= 1
      let task = Task { [weak self] in
        guard !Task.isCancelled else { return }
        let payload = await Self.executeTool(invoke)
        guard let self else { return }
        self.queue.async {
          guard !self.closed, self.inFlight[callId]?.token == token else { return }
          self.inFlight.removeValue(forKey: callId)
          if let payload {
            self.sendResult(id: rawId, result: payload)
          }
          self.closeIfDrained()
        }
      }
      inFlight[callId] = InFlightCall(token: token, task: task)
    }
  }

  private static func executeTool(_ invoke: HarnessMCPToolRegistry.Invocation) async
    -> HarnessJSONValue?
  {
    do {
      let text = try await invoke()
      guard !Task.isCancelled else { return nil }
      return .object([
        "content": .array([.object(["type": .string("text"), "text": .string(text)])])
      ])
    } catch is CancellationError {
      return nil
    } catch {
      guard !Task.isCancelled else { return nil }
      let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
      return toolErrorPayload(message)
    }
  }

  private static func toolErrorPayload(_ message: String) -> HarnessJSONValue {
    .object([
      "content": .array([.object(["type": .string("text"), "text": .string(message)])]),
      "isError": .bool(true),
    ])
  }

  private func sendResult(id: HarnessJSONValue, result: HarnessJSONValue) {
    writeJSON(.object(["jsonrpc": .string("2.0"), "id": id, "result": result]))
  }

  private func sendError(id: HarnessJSONValue, code: Int64, message: String) {
    writeJSON(
      .object([
        "jsonrpc": .string("2.0"),
        "id": id,
        "error": .object(["code": .int(code), "message": .string(message)]),
      ])
    )
  }

  private func writeJSON(_ value: HarnessJSONValue) {
    guard !closed, let data = value.encodeNDJSON() else { return }
    if outBuffer.count - outStart + data.count > Self.maxOutBytes {
      close()
      return
    }
    outBuffer.append(data)
    flush()
  }

  private func flush() {
    while outStart < outBuffer.count {
      let written = outBuffer.withUnsafeBytes { raw -> Int in
        guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
        return Darwin.write(fd, base + outStart, outBuffer.count - outStart)
      }
      if written > 0 {
        outStart += written
        continue
      }
      if written < 0, errno == EINTR { continue }
      if written < 0, errno == EAGAIN || errno == EWOULDBLOCK {
        if outStart >= outBuffer.count - outStart {
          outBuffer.removeSubrange(outBuffer.startIndex..<(outBuffer.startIndex + outStart))
          outStart = 0
        }
        resumeWriteSource()
        return
      }
      close()
      return
    }
    outBuffer.removeAll(keepingCapacity: false)
    outStart = 0
    suspendWriteSource()
    closeIfDrained()
  }

  private func resumeWriteSource() {
    if writeSource == nil {
      let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
      source.setEventHandler { [weak self] in self?.flush() }
      writeSource = source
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

  static func == (lhs: HarnessMCPConnection, rhs: HarnessMCPConnection) -> Bool { lhs === rhs }
  func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
