import Foundation

/// Turns microphone loudness into a smooth 0...1 level for the waveform.
///
/// It follows the room's background noise, so a quiet room stays calm and speech stands out.
/// It reads loudness only and keeps no audio. Expects about 23 updates per second.
struct AudioLevelMeter {
    private static let lowestFloor: Float = -60
    private static let highestFloor: Float = -38
    private static let gateAboveFloor: Float = 5
    private static let range: Float = 26

    private var noiseFloor: Float = -52
    private(set) var level: Float = 0

    @discardableResult
    mutating func update(rms: Double) -> Float {
        let decibels = Float(20 * log10(max(rms, 0.00001)))

        // Falls quickly in pauses and rises slowly, so steady speech is not mistaken for noise.
        if decibels < noiseFloor {
            noiseFloor += (decibels - noiseFloor) * 0.25
        } else {
            noiseFloor += 0.035
        }
        noiseFloor = min(max(noiseFloor, Self.lowestFloor), Self.highestFloor)

        let position = (decibels - noiseFloor - Self.gateAboveFloor) / Self.range
        let target = pow(min(max(position, 0), 1), 0.85)
        level += (target - level) * (target > level ? 0.7 : 0.25)
        return level
    }
}
