import Darwin
import Foundation

final class HarnessAdapterHTTPTransferDelegate: NSObject, URLSessionDataDelegate,
  @unchecked Sendable
{
  typealias TransferResult = URLSessionHarnessAdapterHTTPTransport.TransferResult

  enum Mode {
    case memory
    case file(
      destination: URL,
      fd: Int32,
      onProgress: @Sendable (HarnessAdapterTransferProgress) -> Void
    )
  }

  private struct FinishState {
    let result: Result<TransferResult, Error>
    let session: URLSession?
    let continuation: CheckedContinuation<TransferResult, Error>?
  }

  private let lock = NSLock()
  private let maxBytes: Int64
  private let redirectLimit: Int
  private let requestTimeout: TimeInterval
  private let destination: URL?
  private let onProgress: (@Sendable (HarnessAdapterTransferProgress) -> Void)?
  private let isFileMode: Bool

  private var fileFD: Int32
  private var buffer = Data()
  private var redirectCount = 0
  private var bytesReceived: Int64 = 0
  private var expectedTotalBytes: Int64?
  private var rejectionError: HarnessAdapterError?
  private var cancelled = false
  private var resumed = false
  private var completed = false
  private var session: URLSession?
  private var dataTask: URLSessionDataTask?
  private var continuation: CheckedContinuation<TransferResult, Error>?

  init(
    mode: Mode,
    maxBytes: Int64,
    redirectLimit: Int,
    requestTimeout: TimeInterval
  ) {
    self.maxBytes = maxBytes
    self.redirectLimit = redirectLimit
    self.requestTimeout = requestTimeout
    switch mode {
    case .memory:
      self.isFileMode = false
      self.destination = nil
      self.fileFD = -1
      self.onProgress = nil
    case .file(let destination, let fd, let onProgress):
      self.isFileMode = true
      self.destination = destination
      self.fileFD = fd
      self.onProgress = onProgress
    }
  }

  func start(
    url: URL,
    configuration: URLSessionConfiguration,
    continuation: CheckedContinuation<TransferResult, Error>
  ) {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    queue.name = "dev.orbe.harness.adapter.http"

    let request = makeGETRequest(url: url)

    let taskToResume: URLSessionDataTask? = lock.withLock {
      self.continuation = continuation
      if cancelled || Task.isCancelled {
        cancelled = true
        completed = true
        closeAndCleanupFileLocked(removeFile: true)
        self.continuation = nil
        return nil
      }
      let newSession = URLSession(
        configuration: configuration, delegate: self, delegateQueue: queue)
      let task = newSession.dataTask(with: request)
      self.session = newSession
      self.dataTask = task
      return task
    }

    guard let taskToResume else {
      continuation.resume(throwing: HarnessAdapterError.cancelled)
      return
    }
    taskToResume.resume()

    let (cancelTask, invalidateSession): (URLSessionDataTask?, URLSession?) = lock.withLock {
      resumed = true
      guard cancelled, !completed else { return (nil, nil) }
      return (dataTask, session)
    }
    cancelTask?.cancel()
    invalidateSession?.invalidateAndCancel()
  }

  func cancelFromTask() {
    let (taskToCancel, sessionToInvalidate): (URLSessionDataTask?, URLSession?) = lock.withLock {
      guard !completed else { return (nil, nil) }
      cancelled = true
      guard resumed else { return (nil, nil) }
      return (dataTask, session)
    }
    taskToCancel?.cancel()
    sessionToInvalidate?.invalidateAndCancel()
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    let rejection: HarnessAdapterError? = lock.withLock {
      redirectCount += 1
      if redirectCount > redirectLimit {
        let error = HarnessAdapterError.tooManyRedirects(redirectLimit)
        recordRejectionLocked(error)
        return error
      }
      guard let nextURL = request.url else {
        let error = HarnessAdapterError.insecureURL("")
        recordRejectionLocked(error)
        return error
      }
      do {
        _ = try HarnessAdapterURLPolicy.validateHTTPS(nextURL)
        return nil
      } catch let error as HarnessAdapterError {
        recordRejectionLocked(error)
        return error
      } catch {
        let wrapped = HarnessAdapterError.insecureURL(
          HarnessAdapterURLPolicy.redactForError(nextURL.absoluteString))
        recordRejectionLocked(wrapped)
        return wrapped
      }
    }

    guard rejection == nil, let nextURL = request.url else {
      task.cancel()
      completionHandler(nil)
      return
    }
    // クロスオリジン遷移時に Authorization / Cookie 等を引き継がないよう GET 要求を作り直す。
    completionHandler(makeGETRequest(url: nextURL))
  }

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    let (allow, initialProgress): (Bool, HarnessAdapterTransferProgress?) = lock.withLock {
      guard rejectionError == nil, !cancelled, !completed else { return (false, nil) }
      guard let http = response as? HTTPURLResponse else {
        recordRejectionLocked(.networkError("HTTP 応答ではありません"))
        return (false, nil)
      }
      guard http.statusCode == 200 else {
        recordRejectionLocked(.httpError(statusCode: http.statusCode))
        return (false, nil)
      }
      if http.expectedContentLength > maxBytes {
        recordRejectionLocked(.responseTooLarge(limitBytes: maxBytes))
        return (false, nil)
      }
      expectedTotalBytes = http.expectedContentLength >= 0 ? http.expectedContentLength : nil
      let progress =
        isFileMode
        ? HarnessAdapterTransferProgress(bytesReceived: 0, totalBytes: expectedTotalBytes)
        : nil
      return (true, progress)
    }

    if let initialProgress { onProgress?(initialProgress) }
    completionHandler(allow ? .allow : .cancel)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let outcome: (cancel: Bool, progress: HarnessAdapterTransferProgress?) = lock.withLock {
      guard rejectionError == nil, !cancelled, !completed else { return (false, nil) }
      let (nextTotal, overflow) = bytesReceived.addingReportingOverflow(Int64(data.count))
      if overflow || nextTotal > maxBytes {
        recordRejectionLocked(.responseTooLarge(limitBytes: maxBytes))
        return (true, nil)
      }
      if isFileMode {
        if let writeError = writeAll(data, to: fileFD) {
          recordRejectionLocked(writeError)
          return (true, nil)
        }
        bytesReceived = nextTotal
        return (
          false,
          HarnessAdapterTransferProgress(bytesReceived: nextTotal, totalBytes: expectedTotalBytes)
        )
      }
      buffer.append(data)
      bytesReceived = nextTotal
      return (false, nil)
    }

    if outcome.cancel {
      dataTask.cancel()
    } else if let progress = outcome.progress {
      onProgress?(progress)
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    completeTransfer(transportError: error, allowSuccess: true)
  }

  func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
    completeTransfer(transportError: error, allowSuccess: false)
  }

  private func makeGETRequest(url: URL) -> URLRequest {
    var request = URLRequest(
      url: url,
      cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
      timeoutInterval: requestTimeout
    )
    request.httpMethod = "GET"
    if isFileMode {
      request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    }
    return request
  }

  private func completeTransfer(transportError: Error?, allowSuccess: Bool) {
    let finishState: FinishState? = lock.withLock {
      guard !completed else { return nil }
      completed = true
      let result = resolveOutcomeLocked(transportError: transportError, allowSuccess: allowSuccess)
      let isFailure: Bool
      if case .failure = result { isFailure = true } else { isFailure = false }
      closeAndCleanupFileLocked(removeFile: isFailure)
      let state = FinishState(
        result: result, session: self.session, continuation: self.continuation)
      self.session = nil
      self.dataTask = nil
      self.continuation = nil
      self.buffer.removeAll(keepingCapacity: false)
      return state
    }

    guard let finishState else { return }
    switch finishState.result {
    case .success(let value):
      finishState.session?.finishTasksAndInvalidate()
      finishState.continuation?.resume(returning: value)
    case .failure(let failure):
      finishState.session?.invalidateAndCancel()
      finishState.continuation?.resume(throwing: failure)
    }
  }

  private func resolveOutcomeLocked(
    transportError: Error?,
    allowSuccess: Bool
  ) -> Result<TransferResult, Error> {
    if let rejectionError { return .failure(rejectionError) }
    if cancelled { return .failure(HarnessAdapterError.cancelled) }
    if let transportError {
      if (transportError as? URLError)?.code == .cancelled {
        return .failure(HarnessAdapterError.cancelled)
      }
      return .failure(
        HarnessAdapterError.networkError(
          HarnessTextSanitizer.sanitizeTitle(transportError.localizedDescription)))
    }
    guard allowSuccess else {
      return .failure(HarnessAdapterError.networkError("HTTP セッションが予期せず無効化されました"))
    }
    return isFileMode ? .success(.bytes(bytesReceived)) : .success(.data(buffer))
  }

  private func recordRejectionLocked(_ error: HarnessAdapterError) {
    if rejectionError == nil { rejectionError = error }
  }

  private func closeAndCleanupFileLocked(removeFile: Bool) {
    if fileFD >= 0 {
      Darwin.close(fileFD)
      fileFD = -1
    }
    if removeFile, let destination {
      _ = Darwin.unlink(destination.path)
    }
  }

  private func writeAll(_ data: Data, to fd: Int32) -> HarnessAdapterError? {
    guard fd >= 0 else { return .ioFailure("出力ファイル記述子が閉じられています") }
    return data.withUnsafeBytes { raw -> HarnessAdapterError? in
      guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
      var offset = 0
      while offset < data.count {
        let written = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
        if written > 0 {
          offset += written
          continue
        }
        if written < 0, errno == EINTR { continue }
        return .ioFailure("ダウンロード書込に失敗しました（\(String(cString: strerror(errno)))）")
      }
      return nil
    }
  }
}
