import Foundation

@main struct ReverbTests {
  /// Irregular sizes like the tap's.
  static let blocks = [4096, 512, 1024, 300, 77, 2000, 470, 3333]

  /// Runs `seconds` of `signal` through `reverb` in irregular blocks, the
  /// same in every channel. `change` may adjust it before a block.
  static func run(
    _ reverb: Reverb, rate: Double, channels: Int = 2, seconds: Double,
    change: (Int) -> Void = { _ in }, signal: (Int) -> Double
  ) -> [[Double]] {
    let total = Int(rate * seconds)
    var output = [[Double]](repeating: [], count: channels)
    var frame = [Double](repeating: 0, count: 8)
    var position = 0
    var index = 0
    while position < total {
      change(position)
      let count = min(blocks[index % blocks.count], total - position)
      index += 1
      let active = reverb.begin()
      for at in position..<(position + count) {
        for channel in 0..<channels { frame[channel] = signal(at) }
        if active { reverb.processFrame(&frame) }
        for channel in 0..<channels { output[channel].append(frame[channel]) }
      }
      position += count
    }
    return output
  }

  static func reverb(
    _ settings: Reverb.Settings?, rate: Double = 48000, channels: Int = 2
  ) -> Reverb {
    let reverb = Reverb()
    reverb.prepare(sampleRate: rate, channels: channels)
    reverb.configure(settings)
    return reverb
  }

  static func rms(_ samples: ArraySlice<Double>) -> Double {
    sqrt(samples.reduce(0) { $0 + $1 * $1 } / Double(max(1, samples.count)))
  }

  static func clap(_ index: Int) -> Double { index == 0 ? 0.9 : 0 }

  /// Seconds until the tail of a clap has fallen by 60 dB.
  static func length(_ settings: Reverb.Settings, rate: Double) -> Double {
    let tail = run(reverb(settings, rate: rate), rate: rate, seconds: 8, signal: clap)[0]
    let step = Int(rate / 20)
    let start = rms(tail[(step * 2)..<(step * 3)])
    for part in 3..<160 where rms(tail[(step * part)..<(step * (part + 1))]) < start / 1000 {
      return Double(part) / 20
    }
    return 8
  }

  static func main() throws {
    let hall = Reverb.Settings(mix: 0.4, size: 0.8, damping: 0.4)
    assert(try! Reverb.parse(["enabled": false]) == nil)
    assert(try! Reverb.parse(["enabled": true, "mix": 0.0, "size": 0.8, "damping": 0.4]) == nil)
    assert(try! Reverb.parse(["enabled": true, "mix": 0.4, "size": 0.8, "damping": 0.4]) == hall)
    for bad in [1.1, -0.1, Double.nan] {
      assert((try? Reverb.parse(["enabled": true, "mix": 0.4, "size": bad, "damping": 0.4])) == nil)
    }

    let hum: (Int) -> Double = { 0.3 * sin(2 * .pi * 110 * Double($0) / 48000) }
    let untouched = run(reverb(nil), rate: 48000, seconds: 1, signal: hum)
    assert(untouched.allSatisfy { $0 == (0..<48000).map(hum) }, "Off must pass audio through unchanged")

    for rate in [44100.0, 48000, 96000, 192000] {
      let seconds = length(hall, rate: rate)
      assert(seconds > 1 && seconds < 4, "\(rate) Hz rings \(seconds) s")
    }
    var small = hall
    small.size = 0.2
    var large = hall
    large.size = 0.9
    assert(length(large, rate: 44100) > length(small, rate: 44100) * 1.8, "A larger room rings longer")

    let tail = run(reverb(hall), rate: 48000, seconds: 1, signal: clap)
    assert(tail[0] != tail[1], "The ears must hear different rooms")
    let mono = run(reverb(hall, channels: 1), rate: 48000, channels: 1, seconds: 1, signal: clap)
    assert(rms(mono[0][24000..<48000]) > 1e-6)

    for mix in [0.1, 0.5, 1] {
      let loud = run(
        reverb(Reverb.Settings(mix: mix, size: 1, damping: 0)), rate: 48000, seconds: 4,
        signal: { sin(2 * .pi * 220 * Double($0) / 48000) })
      assert(loud.allSatisfy { $0.allSatisfy { $0.isFinite && abs($0) <= 0.945 } }, "Must not clip")
    }
    let broken = run(reverb(hall), rate: 48000, seconds: 1) { $0 == 5 ? .nan : $0 == 6 ? .infinity : 0.1 }
    assert(broken.allSatisfy { $0.allSatisfy { $0.isFinite } })

    // Turned on, changed and turned off mid-song: no step is much larger
    // than the hum's own, and the room leaves once it has faded.
    let changing = reverb(nil)
    let changed = run(
      changing, rate: 48000, seconds: 3,
      change: { position in
        switch position {
        case ..<24000: break
        case ..<60000: changing.configure(Reverb.Settings(mix: 0.8, size: 0.8, damping: 0.4))
        case ..<96000: changing.configure(Reverb.Settings(mix: 0.2, size: 0.1, damping: 1))
        default: changing.configure(nil)
        }
      }, signal: hum)
    var largest = 0.0
    for index in 1..<changed[0].count { largest = max(largest, abs(changed[0][index] - changed[0][index - 1])) }
    assert(largest < 0.013, "Changing the room must not click: step \(largest)")
    assert(!changing.begin(), "The room must leave once it has faded")
    assert(changed[0].suffix(4000) == (140000..<144000).map(hum)[...], "Unchanged again after it left")

    // A discontinuity empties the room.
    let sought = reverb(hall)
    _ = run(sought, rate: 48000, seconds: 0.1, signal: clap)
    sought.reset()
    assert(run(sought, rate: 48000, seconds: 0.5, signal: { _ in 0 })[0].allSatisfy { abs($0) < 1e-12 })

    // Surround mixes bring their own room.
    assert(!reverb(hall, channels: 6).begin())
    print("PASS: settings, off is exact, tail lengths at 44.1 to 192 kHz, stereo and mono, ceiling, no clicks, fade out, reset, surround")
  }
}
