import Foundation
import Observation

@Observable final class GitHubViewer {
  static let shared = GitHubViewer()

  private(set) var login: String?

  init(login: String? = nil) {
    self.login = login
  }

  func record(_ login: String) {
    if self.login != login { self.login = login }
  }
}
