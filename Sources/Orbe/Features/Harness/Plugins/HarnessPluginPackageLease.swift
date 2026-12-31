import Foundation

final class HarnessPluginPackageLease: Sendable {
  private let packages: Set<HarnessPluginPackage>
  private let usage: HarnessPluginPackageUsage

  fileprivate init(_ packages: Set<HarnessPluginPackage>, usage: HarnessPluginPackageUsage) {
    self.packages = packages
    self.usage = usage
  }

  deinit { usage.release(packages) }
}

final class HarnessPluginPackageUsage: @unchecked Sendable {
  private let lock = NSLock()
  private var counts: [HarnessPluginPackage: Int] = [:]
  @MainActor var onRelease: (() -> Void)?

  func lease(_ packages: Set<HarnessPluginPackage>) -> HarnessPluginPackageLease {
    lock.withLock {
      for package in packages { counts[package, default: 0] += 1 }
    }
    return HarnessPluginPackageLease(packages, usage: self)
  }

  func isInUse(_ package: HarnessPluginPackage) -> Bool {
    lock.withLock { counts[package] != nil }
  }

  fileprivate func release(_ packages: Set<HarnessPluginPackage>) {
    let isAnyUnused = lock.withLock {
      var isAnyUnused = false
      for package in packages {
        guard let count = counts[package], count > 1 else {
          counts[package] = nil
          isAnyUnused = true
          continue
        }
        counts[package] = count - 1
      }
      return isAnyUnused
    }
    guard isAnyUnused else { return }
    Task { @MainActor in self.onRelease?() }
  }
}
