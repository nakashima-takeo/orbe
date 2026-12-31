import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessLinkHoverTests {
  private final class OpenRecorder {
    var requests: [HarnessFileOpenRequest] = []
    var cwds: [String] = []
  }

  private struct LocalLink {
    let view: HarnessInlineLinkTextView
    let hit: HarnessTextLayoutManager.LinkHitRect
  }

  func testOnlyExistingPathsInReplyBecomeLinks() throws {
    let cwd = try makeWorkingFolder(files: ["Sources/a.swift", "docs/設計 書.md"])
    let (window, _) = mountConversation(
      reply: """
        ## 見出し Sources/a.swift:1

        - 地の文 Sources/a.swift:10-20 と Sources/gone.swift と 12:30
        - [設計](docs/%E8%A8%AD%E8%A8%88%20%E6%9B%B8.md)
        - [見出し](docs/%E8%A8%AD%E8%A8%88%20%E6%9B%B8.md#%E8%A1%A8%E7%A4%BA)

        > 引用 `Sources/a.swift:3` と `Sources/gone.swift:3`

        | 場所 |
        | --- |
        | `docs/設計 書.md:4` |

        ```
        Sources/a.swift:5
        ```
        """, cwd: cwd)
    let base = URL(filePath: cwd, directoryHint: .notDirectory).absoluteString
    let expected: Set<String> = [
      "\(base)/Sources/a.swift#L1", "\(base)/Sources/a.swift#L10-L20",
      "\(base)/docs/%E8%A8%AD%E8%A8%88%20%E6%9B%B8.md", "\(base)/Sources/a.swift#L3",
      "\(base)/docs/%E8%A8%AD%E8%A8%88%20%E6%9B%B8.md#L4",
      "\(base)/docs/%E8%A8%AD%E8%A8%88%20%E6%9B%B8.md#表示",
    ]
    func shown() -> Set<String> {
      Set(localLinks(in: window).map(\.hit.payload.target.previewURL))
    }
    _ = waitUntil { shown().count >= expected.count }
    XCTAssertEqual(shown(), expected)
  }

  func testLocalPathLinkOpensAndCopiesResolvedFile() throws {
    let cwd = try makeWorkingFolder(files: ["Sources/a.swift"])
    let (window, recorder) = mountConversation(
      reply: "`Sources/../Sources/a.swift:42` と Sources/ を見る", cwd: cwd)
    placeOffscreen(window)
    XCTAssertTrue(waitUntil { localLinks(in: window).count == 2 }, "前提: ファイルとフォルダがリンクになる")
    let links = localLinks(in: window)
    let file = try XCTUnwrap(links.first { $0.hit.payload.target.previewURL.hasSuffix("#L42") })
    let folder = try XCTUnwrap(links.first { $0.hit.payload.id != file.hit.payload.id })
    let request = HarnessFileOpenRequest(
      path: cwd + "/Sources/a.swift", position: .pointed(.file(.line(42))))

    deliverClick(at: center(of: file), in: window)
    XCTAssertEqual(recorder.requests, [request])

    let menu = try contextMenu(on: file, in: window)
    try perform("エディターで開く", in: menu)
    XCTAssertEqual(recorder.requests, [request, request])
    XCTAssertEqual(recorder.cwds, [cwd, cwd])
    try perform("パスをコピー", in: menu)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), request.path)

    try perform("開く", in: try contextMenu(on: folder, in: window))
    XCTAssertEqual(
      recorder.requests.last, HarnessFileOpenRequest(path: cwd + "/Sources", position: nil))
  }

  func testAccessibleLinksInAssistantBlocksOpenResolvedFilesWithPositions() throws {
    enableSwiftUIAccessibility()
    let cwd = try makeWorkingFolder(files: ["Sources/a.swift", "docs/設計 書.md"])
    let (window, recorder) = mountConversation(
      reply: """
        ## [見出し](https://example.com/title)

        本文 Sources/a.swift:42 と Sources/gone.swift

        > [引用](https://example.com/quote)

        - `Sources/a.swift:10-20`

        | [列名](https://example.com/header) |
        | --- |
        | [設計](docs/%E8%A8%AD%E8%A8%88%20%E6%9B%B8.md#%E8%A1%A8%E7%A4%BA) |

        ```
        Sources/a.swift:5
        ```
        """, cwd: cwd)
    defer { window.contentView = nil }
    let base = URL(filePath: cwd, directoryHint: .notDirectory).absoluteString
    let heading = "%E8%A1%A8%E7%A4%BA"
    let expected: [(title: String, url: String)] = [
      ("見出し", "https://example.com/title"),
      ("Sources/a.swift:42", "\(base)/Sources/a.swift#L42"),
      ("引用", "https://example.com/quote"),
      ("Sources/a.swift:10-20", "\(base)/Sources/a.swift#L10-L20"),
      ("列名", "https://example.com/header"),
      ("設計", "\(base)/docs/%E8%A8%AD%E8%A8%88%20%E6%9B%B8.md#\(heading)"),
    ]
    XCTAssertTrue(
      waitUntil { accessibleLinksInNavigationOrder(in: window).count >= expected.count })
    let elements = accessibleLinksInNavigationOrder(in: window)
    XCTAssertEqual(elements.count, expected.count)
    for (element, link) in zip(elements, expected) {
      XCTAssertEqual(element.accessibilityTitle(), link.title)
      XCTAssertEqual(element.accessibilityURL()?.absoluteString, link.url)
      let owner = try XCTUnwrap(element.accessibilityParent() as? HarnessInlineLinkTextView)
      XCTAssertEqual(owner.streamFocusScope, HarnessStreamFocusScope(itemId: "c-0"))
    }
    for title in ["Sources/a.swift:42", "Sources/a.swift:10-20", "設計"] {
      let link = try XCTUnwrap(elements.first { $0.accessibilityTitle() == title })
      XCTAssertTrue(link.isAccessibilityEnabled())
      XCTAssertTrue(link.accessibilityPerformPress())
    }
    XCTAssertEqual(
      recorder.requests,
      [
        .init(path: cwd + "/Sources/a.swift", position: .pointed(.file(.line(42)))),
        .init(path: cwd + "/Sources/a.swift", position: .pointed(.file(.range(10...20)))),
        .init(path: cwd + "/docs/設計 書.md", position: .heading(heading)),
      ])
    XCTAssertEqual(recorder.cwds, [cwd, cwd, cwd])
    XCTAssertTrue(TestIsolation.openedExternally.isEmpty)
  }

  func testAccessibilityFileURLFragmentsReflectOnlyExplicitFilePositions() {
    let path = "/work/設計 書.md"
    let base = "file:///work/%E8%A8%AD%E8%A8%88%20%E6%9B%B8.md"
    let cases: [(HarnessFileOpenRequest.Position?, String)] = [
      (nil, ""), (.suggested(.file(.line(7))), ""),
      (.pointed(.diff(number: 8, newText: "本文")), ""),
      (.heading("章 1"), "#%E7%AB%A0%201"), (.heading("%E7%AB%A0%201"), "#%E7%AB%A0%201"),
    ]
    for (position, fragment) in cases {
      let target = HarnessInlineLinkTarget.file(path: path, position: position)
      XCTAssertEqual(target.accessibilityURL.absoluteString, base + fragment)
    }
  }

  func testStreamingTailPathStaysPlainUntilSettled() {
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/w",
      previewNow: DesignSceneFixtures.designOpenedAt,
      fileReferenceStore: HarnessFileReferenceStore(fileExists: {
        ["/w/Sources/Orbe", "/w/a.swift", "/tmp/（…"].contains($0)
      }))
    let links = HarnessFileLinkContext(model: model, scope: model.fileReferenceScope)
    for (text, isStreaming, expected) in [
      ("a.swift と Sources/Orbe", true, ["/w/a.swift"]),
      ("a.swift と (Sources/Orbe).", true, ["/w/a.swift"]),
      ("a.swift と file:///tmp/（…", true, ["/w/a.swift"]),
      ("a.swift と file:///tmp/（…", false, ["/w/a.swift", "/tmp/（…"]),
      ("a.swift と Sources/Orbe を", true, ["/w/a.swift", "/w/Sources/Orbe"]),
      ("a.swift と Sources/Orbe", false, ["/w/a.swift", "/w/Sources/Orbe"]),
    ] {
      let window = mountLocalPathView(
        HarnessMarkdownView(
          blocks: HarnessMarkdown.blocks(text), highlightStore: HarnessCodeHighlightStore(),
          showsStreamingCaret: isStreaming, isStaticPreview: true
        ).environment(\.harnessFileLinks, links))
      XCTAssertEqual(
        localLinks(in: window).map(\.hit.payload.target),
        expected.map { .file(path: $0, position: nil) }, "\(text) 生成中: \(isStreaming)")
    }
  }

  private func makeWorkingFolder(files: [String]) throws -> String {
    let cwd = TestScratch.caseDir.appendingPathComponent("work", isDirectory: true)
    for file in files {
      let url = cwd.appendingPathComponent(file)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try "text\n".write(to: url, atomically: true, encoding: .utf8)
    }
    return cwd.standardizedFileURL.path
  }

  private func mountConversation(reply: String, cwd: String) -> (OrbeWindowFake, OpenRecorder) {
    let recorder = OpenRecorder()
    var actions = HarnessStreamActions()
    actions.onOpenFile = { request, cwd in
      recorder.requests.append(request)
      recorder.cwds.append(cwd)
    }
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: cwd,
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: ["s1": [.message(text: reply)]],
      fileReferenceStore: HarnessFileReferenceStore(), actions: actions)
    return (mountLocalPathView(HarnessTabScreenView(model: model)), recorder)
  }

  private func mountLocalPathView(_ view: some View) -> OrbeWindowFake {
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 720, height: 640), styleMask: [.borderless],
        backing: .buffered, defer: false))
    window.isKey = true
    window.contentView = NSHostingView(
      rootView:
        view
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver()))
    flush(window)
    return window
  }

  private func localLinks(in window: NSWindow) -> [LocalLink] {
    guard let root = window.contentView else { return [] }
    return findAll(HarnessInlineLinkTextView.self, in: root).flatMap { view -> [LocalLink] in
      guard let container = view.textContainer else { return [] }
      var ids: Set<Int> = []
      return view.harnessLayoutManager
        .linkHitRects(in: container, origin: view.textContainerOrigin)
        .filter { ids.insert($0.payload.id).inserted }
        .map { LocalLink(view: view, hit: $0) }
    }
  }

  private func center(of link: LocalLink) -> NSPoint {
    link.view.convert(NSPoint(x: link.hit.rect.midX, y: link.hit.rect.midY), to: nil)
  }

  private func contextMenu(on link: LocalLink, in window: NSWindow) throws -> NSMenu {
    try XCTUnwrap(
      link.view.menu(for: try makeMouseEvent(.rightMouseDown, at: center(of: link), in: window)))
  }

  private func perform(_ title: String, in menu: NSMenu) throws {
    let index = try XCTUnwrap(
      menu.items.firstIndex { $0.title == title }, "\(title): \(menu.items.map(\.title))")
    menu.performActionForItem(at: index)
  }
}
