import XCTest

@testable import Orbe

final class HarnessPluginRemoteInputTests: OrbeTestCase {
  func testRepositoryIsReadFromEveryAcceptedForm() throws {
    let accepted = [
      "acme/kit": "https://github.com/acme/kit.git",
      " acme/kit.git/\n": "https://github.com/acme/kit.git",
      "https://github.com/acme/kit/": "https://github.com/acme/kit",
      "https://git.example.com:8443/acme/kit.git": "https://git.example.com:8443/acme/kit.git",
      "ssh://git@git.example.com:2222/acme/kit.git":
        "ssh://git@git.example.com:2222/acme/kit.git",
      "git@github.com:acme/kit.git": "git@github.com:acme/kit.git",
      "https://github.com/acme/kit?tab=readme": "https://github.com/acme/kit",
      "https://github.com/acme/kit/#readme": "https://github.com/acme/kit",
    ]
    for (text, url) in accepted {
      let input = try XCTUnwrap(HarnessPluginRemoteInput(text), text)
      XCTAssertEqual(input.remote.url, url, text)
      XCTAssertEqual(input.treePath, [], text)
    }
    let tree = HarnessPluginRemoteInput(
      "https://github.com/acme/kit/tree/release/1.0/plugins/my%20kit?tab=readme#usage")
    XCTAssertEqual(tree?.remote.url, "https://github.com/acme/kit")
    XCTAssertEqual(tree?.treePath, ["release", "1.0", "plugins", "my kit"])
  }

  func testRepositoryOnAnotherHostIsNamedWithItsHost() {
    let names = [
      "acme/kit": "acme/kit",
      "https://GitHub.com/acme/kit.git": "acme/kit",
      "git@github.com:acme/kit.git": "acme/kit",
      "https://git.example.com:8443/acme/kit.git": "git.example.com/acme/kit",
      "ssh://git@git.example.com/acme/kit": "git.example.com/acme/kit",
    ]
    for (text, name) in names {
      XCTAssertEqual(HarnessPluginRemoteInput(text)?.remote.displayName, name, text)
    }
  }

  func testTextThatCouldReachAnythingButARepositoryIsRefused() {
    let refused = [
      "", "acme", "acme/kit/extra", "../kit", "~/kit", "acme/k it", "acme/\u{202E}kit",
      "http://github.com/acme/kit", "git://github.com/acme/kit", "file:///acme/kit",
      "ext::sh/kit", "https://user:token@github.com/acme/kit", "https://token@github.com/acme/kit",
      "ssh://git:token@github.com/acme/kit", "-acme/kit", "ssh://-oProxyCommand=touch/acme/kit",
      "-oProxyCommand=touch:acme/kit", "https://github.com/acme/kit/blob/main/README.md",
      "acme/kit?tab=readme",
      "git@github.com:acme/kit.git#readme", "acme/kit/tree/main", "acme/kit/tree/main/plugins/foo",
      "https://github.com/acme/kit/tree/main/../../outside",
      "https://github.com/acme/kit/tree/main/%2E%2E/outside",
      "https://github.com/acme/kit/tree/main/%2Egit/hooks",
    ]
    for text in refused { XCTAssertNil(HarnessPluginRemoteInput(text), text) }
  }
}
