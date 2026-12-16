import Foundation

extension HarnessACPConnection {
  func hasSupportedApprovalMode(in preferredModes: [String]) -> Bool {
    guard !preferredModes.isEmpty else { return true }
    guard let option = ioQueue.sync(execute: { Self.modeOption(from: configOptions) }) else {
      return false
    }
    return preferredModes.contains { candidate in
      option.options.contains { $0.value == candidate }
    }
  }

  func isCurrentApprovalMode(in preferredModes: [String]) -> Bool {
    guard !preferredModes.isEmpty else { return true }
    guard let option = ioQueue.sync(execute: { Self.modeOption(from: configOptions) }) else {
      return false
    }
    return preferredModes.contains(option.currentValue)
  }

  func applyInitialApprovalMode(
    preferredModes: [String],
    fallbacks: [HarnessACPApprovalModeFallback]
  ) async throws -> (
    outcome: HarnessACPModeApplyOutcome?,
    downgrade: HarnessACPApprovalPolicyDowngrade?
  ) {
    let initialModeOption = ioQueue.sync { Self.modeOption(from: configOptions) }
    do {
      let outcome = try await applyApprovalMode(
        preferredModes: preferredModes,
        fallbackModeOption: initialModeOption
      )
      return (outcome, nil)
    } catch let primaryError as HarnessACPError {
      guard !fallbacks.isEmpty, Self.allowsResumePolicyDowngrade(for: primaryError) else {
        throw primaryError
      }
      let primaryDetail = primaryError.errorDescription ?? String(describing: primaryError)
      for fallback in fallbacks {
        do {
          if let outcome = try await applyApprovalMode(
            preferredModes: fallback.preferredModes,
            fallbackModeOption: initialModeOption
          ) {
            let appliedMode: String
            switch outcome {
            case .applied(_, let actual), .fallback(_, let actual, _):
              appliedMode = actual
            }
            let downgrade = HarnessACPApprovalPolicyDowngrade(
              policy: fallback.policy,
              requestedMode: preferredModes.first,
              appliedMode: appliedMode,
              detail: primaryDetail
            )
            return (outcome, downgrade)
          }
        } catch let fallbackError as HarnessACPError
          where Self.allowsResumePolicyDowngrade(for: fallbackError)
        {
          continue
        }
      }
      throw primaryError
    }
  }

  func applyApprovalMode(
    preferredModes: [String],
    fallbackModeOption: HarnessACPConfigOption? = nil
  ) async throws -> HarnessACPModeApplyOutcome? {
    guard let primary = preferredModes.first else { return nil }
    guard
      var knownModeOption =
        ioQueue.sync(execute: { Self.modeOption(from: configOptions) }) ?? fallbackModeOption
    else {
      throw HarnessACPError.approvalModeUnavailable(preferred: preferredModes, detail: nil)
    }

    var primaryFailureReason: HarnessACPModeFallbackReason?
    var lastFailureDetail: String?

    for (index, candidate) in preferredModes.enumerated() {
      let liveOption = ioQueue.sync(execute: { Self.modeOption(from: configOptions) })
      if let liveOption {
        knownModeOption = liveOption
      }
      let option = liveOption ?? knownModeOption
      guard option.options.contains(where: { $0.value == candidate }) else {
        if index == 0 { primaryFailureReason = .notInOptions }
        continue
      }
      if let liveOption, liveOption.currentValue == candidate {
        return Self.makeModeApplyOutcome(
          index: index, primary: primary, actual: candidate,
          fallbackReason: primaryFailureReason)
      }
      switch try await sendApprovalModeCandidate(candidate, configId: option.id) {
      case .confirmed:
        return Self.makeModeApplyOutcome(
          index: index, primary: primary, actual: candidate,
          fallbackReason: primaryFailureReason)
      case .rejected(let reason, let detail):
        if index == 0 { primaryFailureReason = reason }
        lastFailureDetail = detail
      }
    }

    throw HarnessACPError.approvalModeUnavailable(
      preferred: preferredModes,
      detail: lastFailureDetail
    )
  }

  private enum ModeCandidateResult {
    case confirmed
    case rejected(reason: HarnessACPModeFallbackReason, detail: String)
  }

  private func sendApprovalModeCandidate(
    _ candidate: String,
    configId: String
  ) async throws -> ModeCandidateResult {
    do {
      let result = try await sendRequest(
        method: "session/set_config_option",
        params: [
          "sessionId": .string(sessionId),
          "configId": .string(configId),
          "value": .string(candidate),
        ]
      )
      guard let rawOptions = result["configOptions"]?.arrayValue else {
        throw HarnessACPError.invalidResponse(
          method: "session/set_config_option",
          detail: "configOptions が配列ではありません"
        )
      }
      let decoded = HarnessACPDecode.configOptions(rawOptions)
      let confirmed = Self.modeOption(from: decoded)?.currentValue
      if confirmed == candidate {
        return .confirmed
      }
      let detail =
        confirmed.map { "要求値「\(candidate)」に対し「\($0)」が返されました。" }
        ?? "応答に mode 項目の現在値が含まれていません。"
      return .rejected(reason: .valueMismatch(actual: confirmed), detail: detail)
    } catch let acpError as HarnessACPError {
      switch acpError {
      case .rpcError:
        let detail = acpError.errorDescription ?? String(describing: acpError)
        return .rejected(reason: .rejected(detail), detail: detail)
      case .executableNotFound, .spawnFailed, .unsupportedProtocolVersion,
        .unsupportedCapability, .invalidResponse, .modelOptionUnavailable,
        .approvalModeUnavailable, .processExited, .connectionClosed:
        throw acpError
      }
    }
  }

  private static func makeModeApplyOutcome(
    index: Int,
    primary: String,
    actual: String,
    fallbackReason: HarnessACPModeFallbackReason?
  ) -> HarnessACPModeApplyOutcome {
    if index == 0 {
      return .applied(requested: primary, actual: actual)
    }
    return .fallback(
      requested: primary,
      actual: actual,
      reason: fallbackReason ?? .notInOptions
    )
  }

  private static func allowsResumePolicyDowngrade(for error: HarnessACPError) -> Bool {
    switch error {
    case .approvalModeUnavailable, .rpcError:
      true
    case .executableNotFound, .spawnFailed, .unsupportedProtocolVersion,
      .unsupportedCapability, .invalidResponse, .modelOptionUnavailable,
      .processExited, .connectionClosed:
      false
    }
  }

  private static func modeOption(
    from options: [HarnessACPConfigOption]
  ) -> HarnessACPConfigOption? {
    options.first { $0.category == "mode" } ?? options.first { $0.id == "mode" }
  }
}
