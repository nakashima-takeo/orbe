import Foundation

public enum SoundEffect: Hashable {
  case delay(time: Double, feedback: Double, damping: Double, mix: Double)

  func apply(to buffer: inout [Double], sampleRate: Double) {
    switch self {
    case .delay(let time, let feedback, let damping, let mix):
      let delaySamples = max(1, Int((time * sampleRate).rounded()))
      var line = [Double](repeating: 0, count: delaySamples)
      let coefficient = exp(-2 * Double.pi * min(max(damping, 1), sampleRate / 2) / sampleRate)
      var lowpassed = 0.0
      var index = 0
      for i in buffer.indices {
        let delayed = line[index]
        lowpassed = (1 - coefficient) * delayed + coefficient * lowpassed
        line[index] = buffer[i] + lowpassed * feedback
        buffer[i] += lowpassed * mix
        index += 1
        if index == delaySamples { index = 0 }
      }
    }
  }
}
