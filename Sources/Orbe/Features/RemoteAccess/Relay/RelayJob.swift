import Foundation
import OrbeRemoteWire

@MainActor
struct RelayJob {
  enum Target {
    case new
    case existing(RelayInstallation, RelayAddress)

    init?(_ operation: RelayInstaller.Operation, _ relay: RelayInstallation?) throws {
      switch (operation, relay) {
      case (.install, nil):
        self = .new
      case (.reinstall, let relay?), (.uninstall, let relay?):
        guard let address = RelayAddress(relay.url) else { throw RelayFailure.unknownRelay }
        self = .existing(relay, address)
      default:
        return nil
      }
    }
  }

  struct Unfinished: Error {
    let worker: String
    let account: RelayInstallation.Account
    let reason: any Error
  }

  let operation: RelayInstaller.Operation
  let target: Target
  let store: any RelayStoring
  let program: RelayProgram

  func run(with api: CloudflareAPI) async throws -> RelayInstaller.Outcome {
    let accounts = try await api.accounts()
    switch target {
    case .new:
      guard accounts.count <= 1 else { throw RelayFailure.severalAccounts }
      guard let account = accounts.first else { throw RelayFailure.noAccount }
      return .placed(try await place(in: account, as: .new, with: api))
    case .existing(let relay, let address):
      guard let account = accounts.first(where: { $0.id == relay.account.id }) else {
        throw RelayFailure.accountNotAuthorized(name: relay.account.name)
      }
      if operation == .uninstall {
        try await api.deleteWorker(address.name, in: account)
        store.removeRelay()
        return .uninstalled
      }
      guard try await api.hasWorker(address.name, in: account) else {
        return .placed(try await place(in: account, as: .replacement, with: api))
      }
      return .placed(try await renew(relay, at: address, in: account, with: api))
    }
  }

  private func place(
    in account: RelayInstallation.Account, as kind: RelayInstaller.Placement.Kind,
    with api: CloudflareAPI
  ) async throws -> RelayInstaller.Placement {
    let (subdomain, isSubdomainNew) = try await subdomain(of: account, with: api)
    guard let address = RelayAddress(subdomain: subdomain) else {
      throw CloudflareRejection(status: 200)
    }
    let relay = RelayInstallation(
      url: address.url, token: Data.remoteNonce(), account: account, programHash: program.hash)
    let upload = try program.upload(accepting: relay.token, createsRoom: true)
    var isPlaced = false
    do {
      try await api.putWorker(address.name, upload, in: account)
      isPlaced = true
      try await api.exposeWorker(address.name, in: account)
      try save {
        try kind == .replacement ? store.replaceRelay(with: relay) : store.saveRelay(relay)
      }
    } catch let rejection as CloudflareRejection where !isPlaced && rejection.isDefinite {
      throw rejection
    } catch {
      throw Unfinished(worker: address.name, account: account, reason: error)
    }
    return .init(kind: kind, isSubdomainNew: isSubdomainNew, route: store.route)
  }

  private func renew(
    _ relay: RelayInstallation, at address: RelayAddress, in account: RelayInstallation.Account,
    with api: CloudflareAPI
  ) async throws -> RelayInstaller.Placement {
    let (subdomain, isSubdomainNew) = try await subdomain(of: account, with: api)
    guard let current = RelayAddress(name: address.name, subdomain: subdomain) else {
      throw CloudflareRejection(status: 200)
    }
    let hasMoved = current != address
    let token = hasMoved ? Data.remoteNonce() : relay.token
    let upload = try program.upload(accepting: token, createsRoom: false)
    try await api.putWorker(current.name, upload, in: account)
    try await api.exposeWorker(current.name, in: account)
    try save {
      try store.saveRelay(
        RelayInstallation(
          url: current.url, token: token, account: account, programHash: program.hash))
    }
    return .init(
      kind: hasMoved ? .moved : .updated, isSubdomainNew: isSubdomainNew, route: store.route)
  }

  private func subdomain(
    of account: RelayInstallation.Account, with api: CloudflareAPI
  ) async throws -> (name: String, isNew: Bool) {
    if let found = try await api.subdomain(of: account) { return (found, false) }
    let name = RelayAddress.newSubdomain()
    try await api.createSubdomain(name, in: account)
    return (name, true)
  }

  private func save(_ change: () throws -> Void) throws {
    do {
      try change()
    } catch {
      throw RelayFailure.notSaved(error.localizedDescription)
    }
  }
}
