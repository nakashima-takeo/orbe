import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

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

  func testInvalidUserRootKeepsRegisteredPluginsAndTrustedRepositoryLayer() throws {
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    try Fixture.skill(in: repo.appendingPathComponent(".orbe"), "keep")
    let kit = TestScratch.caseDir.appendingPathComponent("kit")
    try Fixture.skill(in: kit, "review")

    for userRoot in [
      try XCTUnwrap(URL(string: "https://example.com/home")),
      URL(fileURLWithPath: TestScratch.caseDir.path + "/home\0x"),
    ] {
      let catalog = loadExtensionCatalog(
        userRoot: userRoot, repository: repo,
        policy: .available(
          isRepositoryTrusted: true,
          registeredPlugins: [HarnessRegisteredPluginLocation(id: "kit", folder: kit.path)],
          disabledPlugins: []))

      XCTAssertTrue(catalog.runtime.userRuntimeIncomplete, "\(userRoot)")
      XCTAssertEqual(
        catalog.full.layerDiagnostics.filter { $0.source == .user }.map {
          "\($0.section):\($0.diagnostic.code)"
        },
        ["root:unreadable"], "\(userRoot)")
      XCTAssertEqual(
        catalog.runtime.skills.map(\.name.rawValue).sorted(), ["keep", "kit:review"], "\(userRoot)")
      XCTAssertFalse(catalog.runtime.repositoryRuntimeIncomplete, "\(userRoot)")
    }
  }
}
