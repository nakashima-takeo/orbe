import Foundation

final class HostTextReader {
  private struct Request {
    let id: Int
    let scrollback: Bool
    let completion: (String?) -> Void
  }

  private let connection: HostTerminalConnection
  private let limit: DispatchTimeInterval
  private var requests: [Request] = []
  private var latestID = 0

  init(_ connection: HostTerminalConnection, limit: DispatchTimeInterval) {
    self.connection = connection
    self.limit = limit
  }

  func read(scrollback: Bool, sendsNow: Bool, completion: @escaping (String?) -> Void) {
    latestID += 1
    let request = Request(id: latestID, scrollback: scrollback, completion: completion)
    requests.append(request)
    if sendsNow { send(request) }
    DispatchQueue.main.asyncAfter(deadline: .now() + limit) { [weak self] in
      self?.answer(request.id, with: nil)
    }
  }

  func sendAll() { requests.forEach(send) }

  func answerAll(with read: (_ scrollback: Bool) -> String?) {
    let requests = requests
    self.requests = []
    requests.forEach { $0.completion(read($0.scrollback)) }
  }

  private func send(_ request: Request) {
    connection.readText(scrollback: request.scrollback) { [weak self, id = request.id] in
      self?.answer(id, with: $0)
    }
  }

  private func answer(_ id: Int, with text: String?) {
    guard let index = requests.firstIndex(where: { $0.id == id }) else { return }
    requests.remove(at: index).completion(text)
  }
}
