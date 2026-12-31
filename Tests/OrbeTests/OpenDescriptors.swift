import Foundation

func openDescriptors(of file: URL) -> [Int32] {
  var target = stat()
  guard stat(file.path, &target) == 0,
    let descriptors = try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd")
  else { return [] }
  return descriptors.compactMap(Int32.init).filter { descriptor in
    var opened = stat()
    return fstat(descriptor, &opened) == 0 && opened.st_dev == target.st_dev
      && opened.st_ino == target.st_ino
  }
}
