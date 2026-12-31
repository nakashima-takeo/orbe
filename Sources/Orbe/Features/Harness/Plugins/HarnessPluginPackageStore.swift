import Darwin
import Foundation

enum HarnessPluginPackageStore {
  struct Inventory: Sendable {
    var ids: [String] = []
    var packages: [HarnessPluginPackage] = []
    var staging: [String] = []
  }

  private static let stagingFolderName = ".staging"
  private static let rootLabel = "plugins ディレクトリ"

  static func createStaging(_ name: String) throws -> URL {
    guard let root = HarnessPluginPackage.root else { throw HarnessPluginError.unavailable }
    try withStagingRoot { _, stagingRootFD in
      close(try HarnessManagedDirectory.createExclusiveSubdir(parentFD: stagingRootFD, name: name))
    }
    return root.appendingPathComponent(stagingFolderName, isDirectory: true)
      .appendingPathComponent(name, isDirectory: true)
  }

  static func assemble(
    _ package: String, from checkout: String, in staging: String,
    target: HarnessPluginRepository.Target, links: [String]
  ) throws {
    try withStagingRoot { _, stagingRootFD in
      let stagingFD = try HarnessManagedDirectory.openExistingSubdir(
        parentFD: stagingRootFD, name: staging)
      defer { close(stagingFD) }
      let checkoutFD = try HarnessManagedDirectory.openExistingSubdir(
        parentFD: stagingFD, name: checkout)
      defer { close(checkoutFD) }
      for link in links { try restoreLink(link, in: checkoutFD) }

      let packageFD = try HarnessManagedDirectory.createExclusiveSubdir(
        parentFD: stagingFD, name: package)
      defer { close(packageFD) }
      let pluginName = HarnessPluginPackage.pluginFolderName
      if let name = target.folder.last {
        let parentFD = try openFolder(target.folder.dropLast(), in: checkoutFD)
        defer { close(parentFD) }
        try rename(name, in: parentFD, to: pluginName, in: packageFD)
      } else {
        try rename(checkout, in: stagingFD, to: pluginName, in: packageFD)
      }
      let pluginFD = try HarnessManagedDirectory.openExistingSubdir(
        parentFD: packageFD, name: pluginName)
      defer { close(pluginFD) }
      if target.folder.isEmpty, unlinkat(pluginFD, ".git", 0) != 0 { throw failure(".git") }
    }
    guard let item = target.item else { return }
    guard let data = item.encoded(), let root = HarnessPluginPackage.root else {
      throw HarnessPluginError.unavailable
    }
    let folder = root.appendingPathComponent(
      "\(stagingFolderName)/\(staging)/\(package)", isDirectory: true)
    try data.write(to: HarnessPluginPackage.marketplaceItemFile(in: folder), options: .atomic)
  }

  static func place(
    _ staged: String, from staging: String, as package: HarnessPluginPackage
  ) throws {
    try withStagingRoot { rootFD, stagingRootFD in
      let stagingFD = try HarnessManagedDirectory.openExistingSubdir(
        parentFD: stagingRootFD, name: staging)
      defer { close(stagingFD) }
      let idFD = try HarnessManagedDirectory.openOrCreateSubdir(parentFD: rootFD, name: package.id)
      defer { close(idFD) }
      if faccessat(idFD, package.commit, F_OK, AT_SYMLINK_NOFOLLOW) == 0 {
        try rename(package.commit, in: idFD, to: trashName(), in: stagingRootFD)
      }
      try rename(staged, in: stagingFD, to: package.commit, in: idFD)
    }
  }

  static func inventory() throws -> Inventory {
    var inventory = Inventory()
    guard let root = HarnessPluginPackage.root,
      let rootFD = try HarnessManagedDirectory.openRoot(
        root, label: rootLabel, createIfMissing: false)
    else { return inventory }
    defer { close(rootFD) }
    for name in try HarnessManagedDirectory.listNames(dirFD: rootFD) {
      let isStaging = name == stagingFolderName
      guard isStaging || HarnessIdentifier.isValidPluginName(name),
        let fd = try? HarnessManagedDirectory.openExistingSubdir(parentFD: rootFD, name: name)
      else { continue }
      defer { close(fd) }
      let children = try HarnessManagedDirectory.listNames(dirFD: fd)
      guard !isStaging else {
        inventory.staging = children
        continue
      }
      inventory.ids.append(name)
      inventory.packages += children.filter(HarnessPluginRef.isCommit).compactMap {
        HarnessPluginPackage(id: name, commit: $0)
      }
    }
    return inventory
  }

  static func retire(_ package: HarnessPluginPackage) throws -> String {
    let trash = trashName()
    try withStagingRoot { rootFD, stagingRootFD in
      let idFD = try HarnessManagedDirectory.openExistingSubdir(parentFD: rootFD, name: package.id)
      defer { close(idFD) }
      try rename(package.commit, in: idFD, to: trash, in: stagingRootFD)
    }
    return trash
  }

  static func removeEmptyFolders(of ids: [String]) throws {
    try withStagingRoot { rootFD, _ in
      for id in ids { unlinkat(rootFD, id, AT_REMOVEDIR) }
    }
  }

  static func removeStaging(_ names: [String]) throws {
    try withStagingRoot { _, stagingRootFD in
      for name in names {
        try HarnessManagedDirectory.removeTree(
          parentFD: stagingRootFD, name: name, checkCancellation: true)
      }
    }
  }

  private static func withStagingRoot(_ body: (Int32, Int32) throws -> Void) throws {
    guard let root = HarnessPluginPackage.root,
      let rootFD = try HarnessManagedDirectory.openRoot(
        root, label: rootLabel, createIfMissing: true)
    else { throw HarnessPluginError.unavailable }
    defer { close(rootFD) }
    let stagingRootFD = try HarnessManagedDirectory.openOrCreateSubdir(
      parentFD: rootFD, name: stagingFolderName)
    defer { close(stagingRootFD) }
    try body(rootFD, stagingRootFD)
  }

  private static func restoreLink(_ path: String, in checkoutFD: Int32) throws {
    let components = HarnessAdapterPathValidator.splitSlashUTF8(path)
    guard let name = components.last,
      let parentFD = try? openFolder(components.dropLast(), in: checkoutFD)
    else { return }
    defer { close(parentFD) }
    let fd = openat(parentFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return }
    defer { close(fd) }
    guard
      let destination = try? HarnessAdapterPathValidator.readRegularFileFD(
        fd: fd, maxBytes: Int(PATH_MAX) - 1, label: name),
      !destination.contains(0)
    else { return }
    let target = destination.map { CChar(bitPattern: $0) } + [0]
    guard unlinkat(parentFD, name, 0) == 0, symlinkat(target, parentFD, name) == 0 else {
      throw failure(path)
    }
  }

  private static func openFolder(_ components: ArraySlice<String>, in rootFD: Int32) throws -> Int32
  {
    do {
      return try HarnessAdapterPathValidator.openRelativeDirectory(
        rootFD: rootFD, components: components)
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw HarnessPluginError.storage(error.reason)
    }
  }

  private static func rename(
    _ name: String, in sourceFD: Int32, to newName: String, in destinationFD: Int32
  ) throws {
    guard renameat(sourceFD, name, destinationFD, newName) == 0 else { throw failure(name) }
  }

  private static func trashName() -> String { "trash-\(UUID().uuidString)" }

  private static func failure(_ name: String) -> HarnessPluginError {
    .storage("\(name)（\(String(cString: strerror(errno)))）")
  }
}
