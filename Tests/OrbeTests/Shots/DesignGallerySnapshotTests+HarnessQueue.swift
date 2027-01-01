import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderHarnessQueueSnapshots(dir: URL) throws {
    let texts = DesignSceneFixtures.harnessQueueTexts
    let four = texts.map { HarnessQueuedInput($0) }
    let long = HarnessQueuedInput(DesignSceneFixtures.harnessLongQueuedText)

    try writeQueueRow("harness_queue_single", dir: dir) { [four[0]] }
    try writeQueueRow("harness_queue_multiple", dir: dir) { four }
    try writeQueueRow("harness_queue_typing", dir: dir, draft: "やっぱり A 案で進めて") { four }
    try writeQueueRow("harness_queue_command", dir: dir) { [four[2], four[0], four[1]] }
    try writeQueueRow("harness_queue_all_sent", dir: dir) {
      texts.prefix(2).map { HarnessQueuedInput($0, isSendNowTarget: false) }
    }
    try writeQueueRow("harness_queue_restored", dir: dir, hasRunningTurn: false) {
      texts.map { HarnessQueuedInput($0, isRestored: true) }
    }
    try writeQueueRow("harness_queue_refused", dir: dir, refusesSteering: true) { four }
    try writeQueueRow(
      "harness_queue_inquiry", height: 560, dir: dir,
      inquiries: [DesignSceneFixtures.harnessSamplePermissionInquiry()]
    ) { four }
    try writeQueueRow(
      "harness_queue_inquiry_focused", height: 560, dir: dir,
      arriving: DesignSceneFixtures.harnessSamplePermissionInquiry()
    ) { four }
    try writeQueueRow("harness_queue_narrow", width: 420, dir: dir) { [long] + four }

    try writeQueuePopover("harness_popover_queue", four, dir: dir) { $0.jump(1) }
    try writeQueuePopover("harness_popover_queue_long", [four[0], long], dir: dir) { $0.jump(1) }
    try writeQueuePopover(
      "harness_popover_queue_sent",
      [HarnessQueuedInput(texts[0], isSendNowTarget: false)] + four.dropFirst(), dir: dir)
    let crowded = (1...14).map { HarnessQueuedInput("確認事項 \($0) 件目を片付けてください") }
    try writeQueuePopover("harness_popover_queue_crowded", crowded, dir: dir)
  }

  private func writeQueueRow(
    _ name: String, width: CGFloat = 920, height: CGFloat = 400, dir: URL, draft: String = "",
    refusesSteering: Bool = false, hasRunningTurn: Bool = true,
    inquiries: [HarnessInquiry] = [], arriving: HarnessInquiry? = nil,
    inputs: @escaping () -> [HarnessQueuedInput]
  ) throws {
    try writeInteractiveHarnessPair(
      InteractiveHarnessShot(
        name: "\(name).png",
        size: NSSize(width: width, height: height),
        focus: .composer,
        makeModel: {
          DesignSceneFixtures.harnessQueueModel(
            inputs(), inquiries: inquiries, refusesSteering: refusesSteering,
            hasRunningTurn: hasRunningTurn)
        },
        prepare: {
          $0.composer.updateDraftFromUser(draft)
          guard let arriving else { return }
          $0.inquiries = [arriving]
          $0.syncRuntimeSnapshot()
        }),
      dir: dir)
  }

  private func writeQueuePopover(
    _ name: String, _ inputs: [HarnessQueuedInput], dir: URL,
    prepare: (HarnessQueuePopoverModel) -> Void = { _ in }
  ) throws {
    let stream = DesignSceneFixtures.harnessQueueModel(inputs)
    let popover = try XCTUnwrap(
      HarnessQueuePopoverModel(workspaceId: UUID(), tabId: 1, stream: stream))
    prepare(popover)
    let anchor = HarnessPopoverShotAnchor(stream: stream, kind: .queue)
    try writePNG(
      HarnessPopoverShotStage(stream: stream, anchor: anchor) {
        HarnessQueuePopoverCard(model: popover, maxHeight: $0)
      },
      size: NSSize(width: 920, height: 520), name: "\(name).png", dir: dir,
      until: { anchor.isShown })
  }
}
