import Foundation
import Observation

@MainActor
@Observable
final class HarnessQueuePopoverModel {
  let workspaceId: UUID
  let tabId: Int
  let stream: HarnessStreamModel
  private(set) var focusToken = 0
  private var selection: ModalSelection<UUID>
  @ObservationIgnored private var lastIds: [UUID]
  var onDismiss: (() -> Void)?

  init?(workspaceId: UUID, tabId: Int, stream: HarnessStreamModel) {
    let ids = stream.queuedHumanInputs.map(\.id)
    guard let first = ids.first else { return nil }
    self.workspaceId = workspaceId
    self.tabId = tabId
    self.stream = stream
    lastIds = ids
    selection = ModalSelection(first)
  }

  var inputs: [HarnessQueuedInput] { stream.queuedHumanInputs }
  var selectedId: UUID { selection.value }
  var modality: InputModality {
    get { selection.modality }
    set { selection.modality = newValue }
  }

  func focus() { focusToken &+= 1 }

  func move(_ direction: Int) {
    guard let index = inputs.firstIndex(where: { $0.id == selectedId }) else { return }
    selection.value = inputs[(index + direction + inputs.count) % inputs.count].id
  }

  func jump(_ direction: Int) {
    guard let target = direction < 0 ? inputs.first : inputs.last else { return }
    selection.value = target.id
  }

  func hover(_ input: HarnessQueuedInput) { selection.hoverSelect(input.id) }

  func activate() {
    guard let input = inputs.first(where: { $0.id == selectedId }) else { return }
    sendNow(input)
  }

  func sendNow(_ input: HarnessQueuedInput) {
    guard stream.canSendNow(input) else { return }
    stream.sendNow(input.id)
    onDismiss?()
  }

  func sync() {
    let ids = inputs.map(\.id)
    guard !ids.isEmpty else {
      onDismiss?()
      return
    }
    if !ids.contains(selectedId) {
      let index = lastIds.firstIndex(of: selectedId) ?? 0
      selection.restore(ids[min(index, ids.count - 1)])
    }
    lastIds = ids
  }
}
