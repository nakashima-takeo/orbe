import Foundation

extension HarnessHub {
  struct Metadata {
    let conversationId: String
    let cwd: String
    let workspaceId: UUID
    let workspaceRootPath: String
    let title: String
    let createdAt: Date
    let updatedAt: Date
    let isMaterialized: Bool
    let recorderAttached: Bool
    let sessionSeq: Int
    let approvalPolicy: HarnessApprovalPolicy
    let origin: HarnessConversationOrigin
  }

  struct VerifiedModelChoice {
    let choice: HarnessModelChoice
    let source: HarnessProbeSource
  }

  struct RuntimeDependencies {
    let adapterLauncher: HarnessAdapterLauncher
    let contextProvider: HarnessContextProvider
    let store: HarnessConversationStore?
    let relayBinaryPath: String?
    let processTiming: HarnessProcess.Timing
    let cancelGrace: TimeInterval
    let onModelChoiceUpdated: HarnessModelChoiceObserver?
    let onFatal: ((String) -> Void)?
    let onUsageSignal: ((HarnessUsageSignal) -> Void)?
    let owner: HarnessConversationOwner
    let processRecorder: HarnessProcessRecorder?
  }
}
