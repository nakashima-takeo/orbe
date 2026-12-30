import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessSettingsPaletteCardTests {
  func testFallbackPickerChangesTheDefaultEffortOfTheSelectedModelFromTheKeyboard() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let opus = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")
    try store.setGlobalFallbackPriority([opus])
    let settings = makeFallbackSettings(store: store)
    let window = mount(settings.render)
    settings.openSubpalette(.harnessFallback)
    flush(window)
    let render = settings.render
    let picker = L10n.string(.settingsHarnessFallbackPickerPlaceholder, .ja)
    let isInPicker = { render.fieldVisible && render.placeholder == picker }
    render.selected = try XCTUnwrap(render.rows.firstIndex { $0.label.hasPrefix("候補を追加") })
    render.onActivate()
    flush(window)
    awaitFieldFocus(window)

    for character in "haiku" { send(0, String(character), to: window) }
    send(124, "\u{F703}", to: window)
    XCTAssertTrue(isInPicker(), "effort を変えられないモデルでは一覧を開かない")

    let search = try XCTUnwrap(window.firstResponder as? NSTextView)
    search.selectAll(nil)
    for character in "sonnet" { send(0, String(character), to: window) }
    search.setSelectedRange(NSRange(location: 5, length: 0))
    send(124, "\u{F703}", to: window)
    XCTAssertTrue(isInPicker())
    XCTAssertEqual(search.selectedRange().location, 6, "検索語の途中ではカーソルを動かす")

    send(124, "\u{F703}", to: window)
    XCTAssertFalse(isInPicker())
    send(125, "\u{F701}", to: window)
    send(123, "\u{F702}", to: window)
    XCTAssertTrue(isInPicker())
    XCTAssertEqual(store.defaultEfforts, [:], "← は保存せずに戻る")

    awaitFieldFocus(window)
    send(124, "\u{F703}", to: window)
    send(125, "\u{F701}", to: window)
    send(36, "\r", to: window)
    XCTAssertEqual(store.defaultEfforts, [.claude: ["claude-sonnet-4-6": "low"]])
    XCTAssertTrue(isInPicker())
    XCTAssertEqual(render.query, "sonnet")
    XCTAssertEqual(render.rows[render.selected].label, "sonnet-4-6", "保存すると同じ行へ戻る")
    XCTAssertEqual(store.snapshot().globalFallbackPriority, [opus], "優先順は変えない")
  }

  func testFallbackPickerOpensTheEffortsOfAModelWithoutEffortAfterTheAdapterIsReplaced() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let probeStore = HarnessModelProbeStore(provider: StubHarnessModelProbeProvider())
    let settings = makeFallbackSettings(store: store, probeStore: probeStore)
    settings.openSubpalette(.harnessFallback)
    let render = settings.render
    render.selected = try XCTUnwrap(render.rows.firstIndex { $0.label.hasPrefix("候補を追加") })
    render.onActivate()
    render.selected = try XCTUnwrap(render.rows.firstIndex { $0.label == "haiku-4-5" })
    XCTAssertFalse(render.onRight())

    probeStore.invalidateAdapterConfiguration(for: .claude)

    XCTAssertTrue(render.onRight())
  }

  private func makeFallbackSettings(
    store: HarnessConfigStore, probeStore: HarnessModelProbeStore? = nil
  ) -> SettingsPaletteModel {
    let probeStore = probeStore ?? HarnessModelProbeStore(provider: StubHarnessModelProbeProvider())
    let efforts = HarnessEffortCandidates(
      options: HarnessEffortScene.claudeEfforts, recommended: "medium")
    probeStore.effortCatalog.recordFetched(
      [
        "claude-opus-4-6": efforts, "claude-sonnet-4-6": efforts, "claude-sonnet-4-5": efforts,
        "claude-haiku-4-5": HarnessEffortCandidates(options: [], recommended: nil),
      ], for: .claude, startedAt: .now)
    let options = DesignSceneFixtures.harnessCatalogOptions([
      "claude-opus-4-6", "claude-sonnet-4-6", "claude-sonnet-4-5", "claude-haiku-4-5",
    ])
    let context = HarnessSettingsContext(
      configStore: store, workspaceId: UUID(), workspaceName: "main", repositoryTarget: nil,
      userRoot: TestScratch.caseDir, resolveModelOptions: { $0 == .claude ? options : .empty },
      modelProbeStore: probeStore)
    return SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global), fontNames: ["Menlo"], agents: ["claude"],
      localization: LocalizationStore(language: .ja), harnessContext: context)
  }
}
