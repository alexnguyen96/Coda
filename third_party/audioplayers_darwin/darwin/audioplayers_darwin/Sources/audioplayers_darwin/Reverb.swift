import Foundation

/// A room around the song: eight feedback combs in parallel and four
/// all-passes in a row for each ear, with the public domain tunings of
/// Jezar's Freeverb. The Android app's `Reverb.kt` holds the same one.
///
/// `configure` may run on any thread. `prepare` and `unprepare` allocate and
/// free; everything else runs on the render thread and neither allocates nor
/// waits for a lock. It slides to new settings, so a slider does not click
/// and turning the room off lets it fade. Mono and stereo only: surround
/// mixes bring their own room.
final class Reverb {
  /// How much room, how large and how soft. Each is 0 to 1.
  struct Settings: Equatable {
    var mix: Double
    var size: Double
    var damping: Double
  }

  /// One delay line; `store` is the comb's low-pass.
  private struct Line {
    var samples: UnsafeMutablePointer<Float>
    var size: Int
    var position = 0
    var store: Float = 0
  }

  /// Delay lengths in samples at `tunedRate`; the right ear's are `spread` longer.
  private static let combs = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
  private static let passes = [556, 441, 341, 225]
  private static let spread = 23
  private static let tunedRate = 44100.0
  /// What goes into the combs, and what comes back at a full mix.
  private static let input: Float = 0.015
  private static let wet = 2.25
  private static let silent: Float = 1e-4
  private static let ceiling = Float(pow(10.0, -0.5 / 20.0))

  private let control = NSLock()
  /// Guarded by `control`.
  private var requested: Settings?

  /// Each ear's combs, then its all-passes.
  private var lines: UnsafeMutablePointer<Line>?
  private var memory: UnsafeMutablePointer<Float>?
  private var memorySize = 0
  private var ears = 0
  private var rate = 0.0

  // The render thread's: what is wanted, and what plays now on its way there.
  private var wanted: Settings?
  private var targetDry: Float = 1
  private var targetWet: Float = 0
  private var targetFeedback: Float = 0
  private var targetSoftness: Float = 0
  private var dryNow: Float = 1
  private var wetNow: Float = 0
  private var feedback: Float = 0
  private var softness: Float = 0
  private var slide: Float = 1
  private var peakGain: Float = 1
  private var peakRelease: Float = 1
  /// Whether the lines hold sound.
  private var ringing = false

  deinit {
    unprepare()
  }

  /// The settings of a `setReverb` configuration, nil while it is off.
  /// Throws when a value is missing or out of range.
  static func parse(_ data: [String: Any]) throws -> Settings? {
    guard data["enabled"] as? Bool == true else { return nil }
    func number(_ key: String) throws -> Double {
      guard let value = (data[key] as? NSNumber)?.doubleValue, (0...1).contains(value) else {
        throw AudioPlayerError.error("Invalid reverb")
      }
      return value
    }
    let settings = Settings(
      mix: try number("mix"), size: try number("size"), damping: try number("damping"))
    return settings.mix > 0 ? settings : nil
  }

  func configure(_ settings: Settings?) {
    control.lock()
    requested = settings
    control.unlock()
  }

  func prepare(sampleRate: Double, channels: Int) {
    unprepare()
    guard sampleRate.isFinite, sampleRate > 0, (1...2).contains(channels) else { return }
    rate = sampleRate
    ears = channels
    let tuning = Self.combs + Self.passes
    var sizes: [Int] = []
    for ear in 0..<channels {
      for length in tuning {
        sizes.append(max(1, Int((Double(length + ear * Self.spread) * sampleRate / Self.tunedRate).rounded())))
      }
    }
    memorySize = sizes.reduce(0, +)
    let memory = UnsafeMutablePointer<Float>.allocate(capacity: memorySize)
    memory.initialize(repeating: 0, count: memorySize)
    self.memory = memory
    let lines = UnsafeMutablePointer<Line>.allocate(capacity: sizes.count)
    var start = 0
    for (index, size) in sizes.enumerated() {
      (lines + index).initialize(to: Line(samples: memory + start, size: size))
      start += size
    }
    self.lines = lines
    slide = Float(1 - exp(-1 / (sampleRate * 0.020)))
    peakRelease = Float(1 - exp(-1 / (sampleRate * 0.060)))
    reset()
  }

  func unprepare() {
    lines?.deallocate()
    memory?.deallocate()
    lines = nil
    memory = nil
    memorySize = 0
    ears = 0
    ringing = false
  }

  /// Empties the room after a discontinuity. Render thread.
  func reset() {
    if ringing, let memory, let lines {
      memory.update(repeating: 0, count: memorySize)
      for index in 0..<(ears * (Self.combs.count + Self.passes.count)) {
        lines[index].position = 0
        lines[index].store = 0
      }
    }
    dryNow = 1
    wetNow = 0
    peakGain = 1
    ringing = false
  }

  /// Picks up the requested settings for the next block and returns whether
  /// its frames must go through `processFrame`: until the room has faded
  /// after it was turned off. Render thread.
  func begin() -> Bool {
    if control.try() {
      wanted = requested
      control.unlock()
    }
    guard lines != nil else { return false }
    if wanted == nil && wetNow < Self.silent && peakGain > 0.9999 { reset() }
    guard wanted != nil || ringing else { return false }
    if let wanted {
      targetFeedback = Float(0.7 + 0.28 * wanted.size)
      // The low-pass keeps its cutoff at every sample rate.
      targetSoftness = Float(pow(wanted.damping * 0.4, Self.tunedRate / rate))
    }
    let angle = (wanted?.mix ?? 0) * .pi / 2
    targetDry = Float(cos(angle))
    // A longer room piles up more sound; this keeps every size about as loud
    // as the song itself.
    targetWet = Float(sin(angle) * Self.wet * Double(1 - targetFeedback * targetFeedback).squareRoot())
    if !ringing {
      // The room fades in, already in its shape.
      feedback = targetFeedback
      softness = targetSoftness
      ringing = true
    }
    return true
  }

  /// Puts the first samples of `frame`, one for each ear, into the room.
  func processFrame(_ frame: inout [Double]) {
    guard let lines, frame.count >= ears else { return }
    dryNow += (targetDry - dryNow) * slide
    wetNow += (targetWet - wetNow) * slide
    feedback += (targetFeedback - feedback) * slide
    softness += (targetSoftness - softness) * slide
    var sum: Float = 0
    for ear in 0..<ears {
      if !frame[ear].isFinite { frame[ear] = 0 }
      sum += Float(frame[ear])
    }
    // One source in the room for both ears. The offset far below hearing
    // keeps the tail out of the slow denormal numbers.
    let source = sum * (2 / Float(ears)) * Self.input + 1e-18
    var line = lines
    var peak = 0.0
    for ear in 0..<ears {
      var room: Float = 0
      for _ in 0..<8 {
        let position = line.pointee.position
        let late = line.pointee.samples[position]
        let store = late + (line.pointee.store - late) * softness
        line.pointee.store = store
        line.pointee.samples[position] = source + store * feedback
        line.pointee.position = position + 1 == line.pointee.size ? 0 : position + 1
        room += late
        line += 1
      }
      for _ in 0..<4 {
        let position = line.pointee.position
        let late = line.pointee.samples[position]
        line.pointee.samples[position] = room + late * 0.5
        line.pointee.position = position + 1 == line.pointee.size ? 0 : position + 1
        room = late - room
        line += 1
      }
      frame[ear] = frame[ear] * Double(dryNow) + Double(room * wetNow)
      peak = max(peak, abs(frame[ear]))
    }
    // Song and room together can pass full scale: one gain for both ears,
    // instant attack and a 60 ms release, as the equalizer has.
    let headroom = peak > Double(Self.ceiling) ? Self.ceiling / Float(peak) : 1
    peakGain = headroom < peakGain ? headroom : peakGain + (headroom - peakGain) * peakRelease
    for ear in 0..<ears { frame[ear] *= Double(peakGain) }
  }
}
