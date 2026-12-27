import XCTest

@testable import Orbe

extension UpdateNotesTests {
  func testBareFileURLsDoNotLeakEmbeddedWebOrMailtoLinks() throws {
    try assertRuns(
      "file:///tmp/mailto:team@example.com",
      [ExpectedRun("file:///tmp/mailto:team@example.com")])
    try assertRuns(
      "file:///tmp/report.html?next=https://example.org",
      [ExpectedRun("file:///tmp/report.html?next=https://example.org")])
    try assertRuns(
      "file://localhost?next=https://example.org",
      [ExpectedRun("file://localhost?next=https://example.org")])
    try assertRuns(
      "file://remote（検証）/docs/a.html?next=https://example.org",
      [ExpectedRun("file://remote（検証）/docs/a.html?next=https://example.org")])
    try assertRuns(
      "file://remote（東京、大阪）/a?next=https://example.org",
      [ExpectedRun("file://remote（東京、大阪）/a?next=https://example.org")])
    try assertRuns(
      "file:///tmp/a.txt と https://example.org/a",
      [
        ExpectedRun("file:///tmp/a.txt と "),
        ExpectedRun("https://example.org/a", url: "https://example.org/a"),
      ])
    try assertRuns(
      "file://（例:https://example.org/a）",
      [
        ExpectedRun("file://（例:"),
        ExpectedRun("https://example.org/a", url: "https://example.org/a"),
        ExpectedRun("）"),
      ])
    try assertRuns(
      "mailto:の説明はhttps://example.org/docs",
      [
        ExpectedRun("mailto:の説明は"),
        ExpectedRun("https://example.org/docs", url: "https://example.org/docs"),
      ])
    try assertRuns(
      "mailto:help@example.org(https://example.org/help)",
      [
        ExpectedRun("mailto:help@example.org", url: "mailto:help@example.org"),
        ExpectedRun("("),
        ExpectedRun("https://example.org/help", url: "https://example.org/help"),
        ExpectedRun(")"),
      ])
    try assertRuns(
      "file://（例：/tmp/a）と「https://example.org」",
      [
        ExpectedRun("file://（例：/tmp/a）と「"),
        ExpectedRun("https://example.org", url: "https://example.org"),
        ExpectedRun("」"),
      ])
    try assertRuns(
      "mailto:a@example.org,admin@mailto: 詳細",
      [
        ExpectedRun("mailto:a@example.org,admin@mailto", url: "mailto:a@example.org,admin@mailto"),
        ExpectedRun(": 詳細"),
      ])
  }

  func testBareMailtoNestedSchemesSeparateOutsideDomainPosition() throws {
    try assertRuns(
      "mailto:help@example.org:mailto:!ops@example.org",
      [
        ExpectedRun("mailto:help@example.org", url: "mailto:help@example.org"),
        ExpectedRun(":"),
        ExpectedRun("mailto:!ops@example.org", url: "mailto:!ops@example.org"),
      ])
    try assertRuns(
      "mailto:help@example.org!mailto: 詳細",
      [
        ExpectedRun("mailto:help@example.org", url: "mailto:help@example.org"),
        ExpectedRun("!mailto: 詳細"),
      ])
  }
}
