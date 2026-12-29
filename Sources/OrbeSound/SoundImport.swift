import Foundation

public enum SoundImport {
  public static let maxDuration = 10.0

  private static let truncationFade = 0.2

  private static let declickFade = 0.003

  private static let gainTolerance = 0.02

  private static let maxNeededGainDB = 60.0

  private static let searchMarginDB = 6.0

  public struct Processed: Equatable {
    public let samples: [Float]
    public let duration: Double
  }

  public enum Failure: Error, Equatable { case silent }

  public static func process(_ samples: [Float], sampleRate: Double) throws -> Processed {
    guard sampleRate > 0 else { throw Failure.silent }
    var out = samples.map { $0.isFinite ? $0 : 0 }
    let limit = Int((maxDuration * sampleRate).rounded())
    if out.count > limit {
      out = Array(out[0..<limit])
      fadeOut(&out, seconds: truncationFade, sampleRate: sampleRate)
    }
    declick(&out, sampleRate: sampleRate)
    guard let gain = normalizationGain(out, sampleRate: sampleRate) else { throw Failure.silent }
    return Processed(
      samples: out.map { Float(Double($0) * gain) },
      duration: Double(out.count) / sampleRate)
  }

  private static func fadeOut(_ samples: inout [Float], seconds: Double, sampleRate: Double) {
    let count = min(samples.count, Int(seconds * sampleRate))
    guard count > 1 else { return }
    let first = samples.count - count
    for i in 0..<count {
      samples[first + i] *= Float(1 - Double(i) / Double(count - 1))
    }
  }

  private static func declick(_ samples: inout [Float], sampleRate: Double) {
    let count = min(Int(declickFade * sampleRate), samples.count / 2)
    guard count > 1 else { return }
    for i in 0..<count {
      let ramp = Float(Double(i) / Double(count - 1))
      samples[i] *= ramp
      samples[samples.count - 1 - i] *= ramp
    }
  }

  private static func normalizationGain(_ samples: [Float], sampleRate: Double) -> Double? {
    let target = SoundCatalog.loudnessTargetDB
    let base = measure(samples, gainDB: 0, sampleRate: sampleRate)
    guard base.isFinite else { return nil }
    let need = target - base
    guard need <= maxNeededGainDB else { return nil }
    let span = DynamicsCompressor.ratio * need
    var low = min(need, span) - searchMarginDB
    var high = max(need, span) + searchMarginDB
    guard measure(samples, gainDB: low, sampleRate: sampleRate) <= target,
      measure(samples, gainDB: high, sampleRate: sampleRate) >= target
    else { return nil }
    while high - low > gainTolerance {
      let mid = (low + high) / 2
      if measure(samples, gainDB: mid, sampleRate: sampleRate) < target {
        low = mid
      } else {
        high = mid
      }
    }
    return pow(10, ((low + high) / 2) / 20)
  }

  private static func measure(_ samples: [Float], gainDB: Double, sampleRate: Double) -> Double {
    let gain = Float(pow(10, gainDB / 20))
    let finalized = SoundRenderer.finalize(
      samples.map { $0 * gain }, volume: SoundRenderer.defaultVolume, sampleRate: sampleRate)
    return SoundAnalysis.maxShortTermRMSDB(finalized, sampleRate: sampleRate)
  }
}
