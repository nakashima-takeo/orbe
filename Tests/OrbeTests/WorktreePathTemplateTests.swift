import XCTest

@testable import Orbe

final class WorktreePathTemplateTests: OrbeTestCase {

  func testResolveRepoPathEquivalenceSurvivesTrailingSlash() {
    for base in ["/a/repo", "/a/repo/", "/a/repo//", "/repo/"] {
      XCTAssertEqual(
        WorktreePathTemplate.resolve(template: "{repo_path}-wt/{slug}", repoPath: base, slug: "s"),
        WorktreePathTemplate.resolve(
          template: "{parent}/{repo}-wt/{slug}", repoPath: base, slug: "s"),
        "場所が \(base) でも 2 つの書き方は同値")
    }
  }

  func testResolveExpandsLeadingTilde() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    XCTAssertEqual(
      WorktreePathTemplate.resolve(
        template: "~/wt/{repo}/{slug}", repoPath: "/p/orbe", slug: "feat-x"),
      "\(home)/wt/orbe/feat-x")
  }

  func testResolveSubstitutesEveryPlaceholder() {
    for token in WorktreePathTemplate.placeholders {
      let resolved = WorktreePathTemplate.resolve(
        template: "/wt/\(token)/{slug}", repoPath: "/parent/repo", slug: "s")
      XCTAssertFalse(resolved.contains(token), "\(token) が未置換のまま残った: \(resolved)")
    }
  }

  func testResolveStandardizesPath() {
    XCTAssertEqual(
      WorktreePathTemplate.resolve(template: "{parent}//wt/./{slug}", repoPath: "/p/r", slug: "s"),
      "/p/wt/s", "重複スラッシュ・`.` は standardize で畳む")
  }

  func testDefaultTemplateMatchesLegacyRule() {
    XCTAssertEqual(
      WorktreePathTemplate.resolve(
        template: WorktreePathTemplate.defaultTemplate, repoPath: "/Users/x/github/orbe",
        slug: "issue-42"),
      "/Users/x/github/orbe-worktrees/issue-42")
  }

  func testLexicallyStandardizedFoldsPathSyntax() {
    XCTAssertEqual(
      WorktreePathTemplate.lexicallyStandardized("/private/tmp/r/wt/"), "/private/tmp/r/wt")
    XCTAssertEqual(WorktreePathTemplate.lexicallyStandardized("/a//b/./c"), "/a/b/c")
    XCTAssertEqual(WorktreePathTemplate.lexicallyStandardized("/a/b/../c"), "/a/c")
    XCTAssertEqual(WorktreePathTemplate.lexicallyStandardized("/a/../../b"), "/b", "絶対の /.. は /")
  }

  func testLexicallyStandardizedKeepsLeadingParentRefs() {
    XCTAssertEqual(WorktreePathTemplate.lexicallyStandardized("../a/b"), "../a/b")
    XCTAssertEqual(WorktreePathTemplate.lexicallyStandardized("a/../../b"), "../b")
  }

  func testPresetsAreValidAndLedByDefault() {
    XCTAssertEqual(
      WorktreePathTemplate.presets.first?.template, WorktreePathTemplate.defaultTemplate)
    XCTAssertEqual(
      WorktreePathTemplate.presets[2].template, "{repo_path}/.worktrees/{slug}",
      "repo 内配置は親へ上がって名前で降り直さず `{repo_path}` で一息に書く")
    for preset in WorktreePathTemplate.presets {
      XCTAssertNil(WorktreePathTemplate.validate(preset.template), preset.template)
    }
    XCTAssertEqual(
      Set(WorktreePathTemplate.presets.map(\.template)).count, WorktreePathTemplate.presets.count,
      "同じテンプレートの行を二重に出さない")
  }

  func testDistinguishesRepository() {
    XCTAssertTrue(WorktreePathTemplate.distinguishesRepository("{parent}/{repo}-worktrees/{slug}"))
    XCTAssertTrue(WorktreePathTemplate.distinguishesRepository("{repo_path}/.worktrees/{slug}"))
    XCTAssertFalse(WorktreePathTemplate.distinguishesRepository("~/wt/{slug}"))
    XCTAssertFalse(
      WorktreePathTemplate.distinguishesRepository("{parent}/{slug}"),
      "{parent} は repo 由来だが repo を区別しない（同じ親に並ぶ repo 同士で衝突する）")
  }

  func testValidateRejectsUnknownToken() {
    XCTAssertEqual(
      WorktreePathTemplate.validate("/wt/{branch}/{slug}"), .unknownToken("{branch}"))
  }

  func testValidateRejectsUnclosedBrace() {
    XCTAssertEqual(WorktreePathTemplate.validate("/wt/{slug}/{repo"), .unknownToken("{repo"))
  }

  func testValidateRejectsMissingSlug() {
    XCTAssertEqual(WorktreePathTemplate.validate("/wt/{repo}"), .missingSlug)
  }

  func testValidateRejectsRelativePath() {
    XCTAssertEqual(WorktreePathTemplate.validate("wt/{slug}"), .notAbsolute)
    XCTAssertEqual(WorktreePathTemplate.validate("{slug}/wt"), .notAbsolute)
  }

  func testSettingChangeValidatesTemplate() {
    XCTAssertNotNil(
      SettingChange(key: "worktree-dir", jsonValue: "~/wt/{repo}/{slug}"), "妥当なテンプレートは受理")
    XCTAssertNotNil(
      SettingChange(key: "worktree-dir", jsonValue: "{repo_path}/.worktrees/{slug}"),
      "{repo_path} も既知の語として受理")
    XCTAssertNil(
      SettingChange(key: "worktree-dir", jsonValue: "~/wt/{repo}"), "{slug} 欠落は拒否")
    XCTAssertNil(SettingChange(key: "worktree-dir", jsonValue: "wt/{slug}"), "相対解決は拒否")
    XCTAssertNil(SettingChange(key: "worktree-dir", jsonValue: ""), "空文字は拒否")
    XCTAssertNil(SettingChange(key: "worktree-dir", jsonValue: 42), "型不一致は拒否")
    XCTAssertNotNil(
      SettingChange(key: "worktree-dir", jsonValue: NSNull()), "null は解除（継承へ）として受理")
  }

  func testCombiningMarksDoNotBypassSlugResolveValidateOrStandardization() {
    XCTAssertEqual(WorktreePathTemplate.slug(forBranch: "feat/\u{0301}x"), "feat-\u{0301}x")
    XCTAssertEqual(WorktreePathTemplate.slug(forBranch: "../\u{0308}evil"), "..-\u{0308}evil")
    XCTAssertEqual(
      WorktreePathTemplate.slug(forBranch: "\u{0600}/a/\u{FE0F}b"), "\u{0600}-a-\u{FE0F}b")

    XCTAssertEqual(
      WorktreePathTemplate.resolve(
        template: "{repo_path}\u{0301}/{slug}\u{0301}", repoPath: "/parent/repo", slug: "s"),
      "/parent/repo\u{0301}/s\u{0301}")
    XCTAssertEqual(
      WorktreePathTemplate.resolve(
        template: "{parent}\u{0308}/{repo}\u{FE0F}/\u{0600}{slug}",
        repoPath: "/parent/repo", slug: "s"),
      "/parent\u{0308}/repo\u{FE0F}/\u{0600}s")

    XCTAssertEqual(
      WorktreePathTemplate.lexicallyStandardized("/a/b/../\u{0301}c"), "/a/\u{0301}c")
    XCTAssertEqual(
      WorktreePathTemplate.lexicallyStandardized("/\u{0301}a/./\u{0308}b"),
      "/\u{0301}a/\u{0308}b")
    XCTAssertEqual(
      WorktreePathTemplate.lexicallyStandardized("/a\u{0600}/../b"), "/b")
    XCTAssertEqual(
      WorktreePathTemplate.lexicallyStandardized("\u{0600}/a/../b"), "\u{0600}/b")

    XCTAssertEqual(
      WorktreePathTemplate.validate("/wt/{\u{0301}bad}/{slug}"), .unknownToken("{\u{0301}bad}"))
    XCTAssertEqual(
      WorktreePathTemplate.validate("/wt/{bad}\u{0301}/{slug}"), .unknownToken("{bad}"))
    XCTAssertEqual(
      WorktreePathTemplate.validate("/wt/{\u{0301}unclosed/{slug}"),
      .unknownToken("{\u{0301}unclosed/{slug}"))
    XCTAssertNil(WorktreePathTemplate.validate("/wt/{slug}\u{0301}"))
    XCTAssertNil(WorktreePathTemplate.validate("/\u{0301}wt/\u{0600}{slug}"))

    XCTAssertTrue(WorktreePathTemplate.distinguishesRepository("/wt/{repo}\u{0301}/{slug}"))
    XCTAssertTrue(WorktreePathTemplate.distinguishesRepository("{repo_path}\u{0301}/{slug}"))
  }
}
