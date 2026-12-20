import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ユーザー層ルートとして受理する URL（付帯要素・非ローカルホスト・`%2F`・NUL を含まない絶対 `file://`）と、
/// 受理できないときにユーザー層だけを読込失敗にしてリポジトリ層を残すことを守る。
extension HarnessExtensionCatalogLoaderTests {
  func testUserRootAcceptsOnlyPlainLocalFileURLAndKeepsLiteralPercents() throws {
    let rejected = [
      "file:///tmp/a%2Fb",
      "file:///tmp/a%2fb",
      "file:///tmp/a%00b",
      "file:///tmp/a%FFb",
      "file://other.example/tmp/u",
      "file://%6cocalhost/tmp/u",
      "file://user@localhost/tmp/u",
      "file://user:pass@localhost/tmp/u",
      "file://localhost:8080/tmp/u",
      "file:///tmp/u?",
      "file:///tmp/u#",
      "https://example.com/tmp/u",
      "file:relative/u",
    ]
    for raw in rejected {
      let url = try XCTUnwrap(URL(string: raw, encodingInvalidCharacters: false), raw)
      XCTAssertNil(HarnessExtensionPackageReader.validatedUserRootPath(url), raw)
    }
    XCTAssertNil(
      HarnessExtensionPackageReader.validatedUserRootPath(URL(fileURLWithPath: "/tmp/a\0b")))

    let accepted = [
      ("file:///", "/"),
      ("file:///tmp/u///", "/tmp/u"),
      ("file://LOCALHOST/tmp/u", "/tmp/u"),
      ("file:///tmp/%2500", "/tmp/%00"),
      ("file:///tmp/%252F", "/tmp/%2F"),
      ("file:///%CC%81", "/\u{0301}"),
    ]
    for (raw, expected) in accepted {
      let url = try XCTUnwrap(URL(string: raw, encodingInvalidCharacters: false), raw)
      XCTAssertEqual(HarnessExtensionPackageReader.validatedUserRootPath(url), expected, raw)
    }
  }

  func testInvalidUserRootFailsOnlyUserLayerAndKeepsTrustedRepositoryLayer() throws {
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    try Fixture.skill(in: repo.appendingPathComponent(".orbe"), "keep")

    for userRoot in [
      try XCTUnwrap(URL(string: "https://example.com/home")),
      URL(fileURLWithPath: TestScratch.caseDir.path + "/home\0x"),
    ] {
      let catalog = loadExtensionCatalog(
        userRoot: userRoot, repository: repo, policy: Fixture.policy(trusted: true))

      XCTAssertTrue(catalog.runtime.userRuntimeIncomplete, "\(userRoot)")
      XCTAssertEqual(
        catalog.full.layerDiagnostics.filter { $0.source == .user }.map {
          "\($0.section):\($0.diagnostic.code)"
        },
        ["root:unreadable"], "\(userRoot)")
      XCTAssertEqual(catalog.runtime.skills.map(\.name.rawValue), ["keep"], "\(userRoot)")
      XCTAssertFalse(catalog.runtime.repositoryRuntimeIncomplete, "\(userRoot)")
    }
  }
}
