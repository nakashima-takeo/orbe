import Foundation

extension SampleScreen {
  @MainActor func makeState() -> AppState {
    let state = AppState(macs: SampleMacs(data, failingOnce: failingOnce))
    let registration = state.macs.scannedRegistration
    switch self {
    case .list, .offline: break
    case .gw: state.path = [.detail(.tab(SampleData.gatewayTab))]
    case .emit: state.path = [.detail(.tab(SampleData.emitTab))]
    case .plan: state.path = [.detail(.tab(SampleData.reconnectTab))]
    case .docs: state.path = [.detail(.tab(SampleData.docsTab))]
    case .job: state.path = [.detail(.request(SampleData.jobRequest))]
    case .mac, .tail: state.path = [.detail(.tab(SampleData.cellTab))]
    case .fail:
      state.path = [.detail(.tab(SampleData.gatewayTab))]
      var draft = QuestionDraft(SampleTexts.cleanupQuestions)
      draft.move(to: 1)
      state.submit(&draft, to: SampleData.gatewayRequest)
      state[draft: SampleData.gatewayRequest, SampleTexts.cleanupQuestions] = draft
    case .spaces: state.show(.workspaces)
    case .rate:
      state.show(.workspaces)
      state.path = [.detail(.tab(SampleData.rateTab))]
    case .server:
      state.show(.workspaces)
      state.path = [.detail(.tab(SampleData.serverTab))]
    case .new:
      state.show(.workspaces)
      state.openNewConversation(
        in: WorkspaceRef(mac: SampleData.macBookPro, id: SampleData.core.id))
    case .add:
      state.show(.workspaces)
      state.path = [.settings(), .addMac]
    case .confirm:
      state.show(.workspaces)
      state.path = [.settings(), .addMac, .confirmMac(registration)]
    case .refused:
      state.show(.workspaces)
      let hasFailed = !state.register(registration, deviceName: "iPhone")
      state.path = [.settings(), .addMac, .confirmMac(registration, hasFailed: hasFailed)]
    case .settings:
      state.show(.workspaces)
      state.path = [.settings(opening: SampleData.macMini)]
    case .diff: state.path = [.detail(.request(SampleData.adapterRequest))]
    case .heading: state.path = [.detail(.tab(SampleData.buildTab))]
    case .arguments: state.path = [.detail(.request(SampleData.issueRequest))]
    case .omitted: state.path = [.detail(.request(SampleData.formatRequest))]
    }
    return state
  }

  private var data: SampleData {
    switch self {
    case .plan: SampleData(now: Date(), including: .plan)
    case .mac:
      SampleData(now: Date(), including: .macOnlyRequest(screen: SampleTexts.cellScreen))
    case .tail:
      SampleData(now: Date(), including: .macOnlyRequest(screen: SampleTexts.longCellScreen))
    case .heading: SampleData(now: Date(), including: .macOnlyWithoutScreen)
    case .diff: SampleData(now: Date(), including: .secondRequest)
    case .arguments, .omitted: SampleData(now: Date(), including: .otherPermissions)
    case .offline, .settings: SampleData(now: Date(), isMacMiniOffline: true)
    default: SampleData(now: Date())
    }
  }

  private var failingOnce: Set<SampleMacs.Operation> {
    switch self {
    case .fail: [.answer]
    case .refused: [.register]
    default: []
    }
  }
}
