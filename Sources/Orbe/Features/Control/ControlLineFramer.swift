import Foundation

struct LineFramer {
  private var buffer = Data()
  private var scanned = 0
  private let maxLineBytes: Int

  init(maxLineBytes: Int) { self.maxLineBytes = maxLineBytes }

  enum Outcome: Equatable {
    case lines([Data])
    case overflow
  }

  mutating func feed(_ bytes: Data) -> Outcome {
    buffer.append(bytes)
    var out: [Data] = []
    while let nl = buffer[buffer.index(buffer.startIndex, offsetBy: scanned)...]
      .firstIndex(of: 0x0A)
    {
      let line = buffer.subdata(in: buffer.startIndex..<nl)
      buffer.removeSubrange(buffer.startIndex...nl)
      scanned = 0
      if !line.isEmpty { out.append(line) }
    }
    scanned = buffer.count
    if buffer.count > maxLineBytes { return .overflow }
    return .lines(out)
  }
}
