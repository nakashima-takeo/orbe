import Darwin
import Foundation

extension HarnessManagedDirectory {
  private struct RemovalFrame {
    let components: [String]
    let entered: Bool
  }

  static func removeTree(
    parentFD: Int32,
    name: String,
    checkCancellation: Bool = false
  ) throws {
    if checkCancellation, Task.isCancelled { throw Failure.cancelled }
    let safeName = HarnessTextSanitizer.sanitizeTitle(name)
    var st = stat()
    if fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
      if errno == ENOENT { return }
      throw Failure.io(
        "削除対象 \(safeName) の属性取得に失敗しました（\(String(cString: strerror(errno)))）")
    }
    if (st.st_mode & S_IFMT) != S_IFDIR {
      if unlinkat(parentFD, name, 0) != 0, errno != ENOENT {
        throw Failure.io(
          "ファイル \(safeName) の削除に失敗しました（\(String(cString: strerror(errno)))）")
      }
      return
    }

    guard let rootDirFD = try openDirRecoveringPermission(parentFD: parentFD, name: name) else {
      return
    }
    do {
      try drainDirectoryTree(rootDirFD: rootDirFD, checkCancellation: checkCancellation)
      Darwin.close(rootDirFD)
    } catch {
      Darwin.close(rootDirFD)
      throw error
    }
    if unlinkat(parentFD, name, AT_REMOVEDIR) != 0, errno != ENOENT {
      throw Failure.io(
        "ディレクトリ \(safeName) の削除に失敗しました（\(String(cString: strerror(errno)))）")
    }
  }

  private static func openDirRecoveringPermission(parentFD: Int32, name: String) throws -> Int32? {
    var fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    if fd < 0, errno == EACCES {
      _ = fchmodat(parentFD, name, 0o700, AT_SYMLINK_NOFOLLOW)
      fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }
    guard fd >= 0 else {
      let code = errno
      if code == ENOENT { return nil }
      let safe = HarnessTextSanitizer.sanitizeTitle(name)
      throw Failure.io(
        "ディレクトリ \(safe) を開けません（\(String(cString: strerror(code)))）")
    }
    return fd
  }

  private static func drainDirectoryTree(rootDirFD: Int32, checkCancellation: Bool) throws {
    var stack = [RemovalFrame(components: [], entered: false)]
    while let frame = stack.popLast() {
      if checkCancellation, Task.isCancelled { throw Failure.cancelled }
      if frame.entered {
        try removeEmptyRelativeDir(rootDirFD: rootDirFD, components: frame.components)
        continue
      }
      guard
        let subdirs = try unlinkFilesAndCollectSubdirs(
          rootDirFD: rootDirFD, components: frame.components, checkCancellation: checkCancellation)
      else { continue }
      if !frame.components.isEmpty {
        stack.append(RemovalFrame(components: frame.components, entered: true))
      }
      for sub in subdirs {
        stack.append(RemovalFrame(components: frame.components + [sub], entered: false))
      }
    }
  }

  private static func unlinkFilesAndCollectSubdirs(
    rootDirFD: Int32,
    components: [String],
    checkCancellation: Bool
  ) throws -> [String]? {
    let dirFD: Int32
    do {
      dirFD = try HarnessAdapterPathValidator.openRelativeDirectory(
        rootFD: rootDirFD, components: components[...], recoverPermission: true)
    } catch HarnessAdapterPathValidator.PathResolutionError.entryNotFound {
      return nil
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw Failure.io(error.reason)
    }
    defer { Darwin.close(dirFD) }

    _ = fchmod(dirFD, 0o700)
    let children = try listNames(dirFD: dirFD)
    var subdirs: [String] = []
    for child in children {
      if checkCancellation, Task.isCancelled { throw Failure.cancelled }
      let safe = HarnessTextSanitizer.sanitizeTitle(child)
      var st = stat()
      if fstatat(dirFD, child, &st, AT_SYMLINK_NOFOLLOW) != 0 {
        if errno == ENOENT { continue }
        throw Failure.io(
          "削除対象 \(safe) の属性取得に失敗しました（\(String(cString: strerror(errno)))）")
      }
      if (st.st_mode & S_IFMT) == S_IFDIR {
        subdirs.append(child)
      } else if unlinkat(dirFD, child, 0) != 0, errno != ENOENT {
        throw Failure.io(
          "ファイル \(safe) の削除に失敗しました（\(String(cString: strerror(errno)))）")
      }
    }
    return subdirs
  }

  private static func removeEmptyRelativeDir(rootDirFD: Int32, components: [String]) throws {
    guard let leaf = components.last else { return }
    let parentFD: Int32
    do {
      parentFD = try HarnessAdapterPathValidator.openRelativeDirectory(
        rootFD: rootDirFD, components: components.dropLast(), recoverPermission: true)
    } catch HarnessAdapterPathValidator.PathResolutionError.entryNotFound {
      return
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw Failure.io(error.reason)
    }
    defer { Darwin.close(parentFD) }

    if unlinkat(parentFD, leaf, AT_REMOVEDIR) != 0, errno != ENOENT {
      let code = errno
      let safe = HarnessTextSanitizer.sanitizeTitle(leaf)
      throw Failure.io(
        "ディレクトリ \(safe) の削除に失敗しました（\(String(cString: strerror(code)))）")
    }
  }
}
