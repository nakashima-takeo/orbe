import Foundation

extension ControlServer {
  func quitForUpdate(id: Any?, params _: ControlParams, conn: Connection) {
    DispatchQueue.main.async {
      self.onQuitForUpdate { accepted in
        self.queue.async { conn.respond(id: id, result: .success(["accepted": accepted])) }
      }
    }
  }
}
