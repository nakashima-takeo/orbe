import Foundation

public enum SoundAnalysis {
  public struct SpectralPeak {
    public let frequency: Double
    public let levelDB: Double
  }

  public struct Result {
    public let duration: Double
    public let peakDB: Double
    public let rmsDB: Double
    public let maxShortTermRMSDB: Double
    public let crestDB: Double
  }

  public static func analyze(_ samples: [Float], sampleRate: Double) -> Result {
    let peak = peakDB(samples)
    let rms = rmsDB(samples)
    return Result(
      duration: Double(samples.count) / sampleRate,
      peakDB: peak,
      rmsDB: rms,
      maxShortTermRMSDB: maxShortTermRMSDB(samples, sampleRate: sampleRate),
      crestDB: peak - rms)
  }

  public static func peakDB(_ samples: [Float]) -> Double {
    let peak = samples.reduce(0.0) { max($0, Double(abs($1))) }
    return 20 * log10(peak)
  }

  public static func rmsDB(_ samples: [Float]) -> Double {
    guard !samples.isEmpty else { return -.infinity }
    let sum = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
    return 10 * log10(sum / Double(samples.count))
  }

  public static func maxShortTermRMSDB(_ samples: [Float], sampleRate: Double) -> Double {
    guard !samples.isEmpty else { return -.infinity }
    let window = Int(sampleRate * 0.3)
    guard window > 0, samples.count > window else { return rmsDB(samples) }
    var prefix = [Double](repeating: 0, count: samples.count + 1)
    for (i, sample) in samples.enumerated() {
      prefix[i + 1] = prefix[i] + Double(sample) * Double(sample)
    }
    let hop = max(1, Int(sampleRate * 0.05))
    var best = 0.0
    var start = 0
    while start + window <= samples.count {
      best = max(best, (prefix[start + window] - prefix[start]) / Double(window))
      start += hop
    }
    return 10 * log10(best)
  }

  public static func spectralPeaks(_ samples: [Float], sampleRate: Double, count: Int)
    -> [SpectralPeak]
  {
    guard samples.count >= 16 else { return [] }
    let window = min(4096, samples.count)
    var start = 0
    var peak: Float = 0
    for (i, sample) in samples.enumerated() where abs(sample) > peak {
      peak = abs(sample)
      start = i
    }
    start = min(start, samples.count - window)

    var windowed = [Double](repeating: 0, count: window)
    for i in 0..<window {
      let hann = 0.5 * (1 - cos(2 * Double.pi * Double(i) / Double(window - 1)))
      windowed[i] = Double(samples[start + i]) * hann
    }
    let bins = window / 2
    var magnitudes = [Double](repeating: 0, count: bins)
    for k in 1..<bins {
      let angle = -2 * Double.pi * Double(k) / Double(window)
      let rotateCos = cos(angle)
      let rotateSin = sin(angle)
      var cosine = 1.0
      var sine = 0.0
      var real = 0.0
      var imaginary = 0.0
      for value in windowed {
        real += value * cosine
        imaginary += value * sine
        let next = cosine * rotateCos - sine * rotateSin
        sine = cosine * rotateSin + sine * rotateCos
        cosine = next
      }
      magnitudes[k] = (real * real + imaginary * imaginary).squareRoot()
    }

    guard let strongest = magnitudes.max(), strongest > 0 else { return [] }
    var found: [SpectralPeak] = []
    for k in 2..<(bins - 1)
    where magnitudes[k] > magnitudes[k - 1] && magnitudes[k] >= magnitudes[k + 1] {
      let level = 20 * log10(magnitudes[k] / strongest)
      guard level > -60 else { continue }
      found.append(
        SpectralPeak(frequency: Double(k) * sampleRate / Double(window), levelDB: level))
    }
    return Array(found.sorted { $0.levelDB > $1.levelDB }.prefix(count))
  }
}
