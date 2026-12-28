import Foundation
import VorssaintBloodCore

struct VoiceActivityDetector {
    private let activationLevel: CGFloat
    private let immediateActivationLevel: CGFloat
    private let requiredActiveFrames: Int
    private let hangoverDuration: TimeInterval
    private var consecutiveActiveFrames = 0
    private var activeUntil = -TimeInterval.infinity

    init(
        activationLevel: CGFloat = 0.012,
        immediateActivationLevel: CGFloat = 0.04,
        requiredActiveFrames: Int = 2,
        hangoverDuration: TimeInterval = 0.75
    ) {
        self.activationLevel = activationLevel
        self.immediateActivationLevel = immediateActivationLevel
        self.requiredActiveFrames = requiredActiveFrames
        self.hangoverDuration = hangoverDuration
    }

    mutating func process(level: CGFloat, at timestamp: TimeInterval) {
        var frames = Int64(consecutiveActiveFrames)
        var until = activeUntil
        vcore_vad_process(
            Double(level),
            timestamp,
            Double(activationLevel),
            Double(immediateActivationLevel),
            Int64(requiredActiveFrames),
            hangoverDuration,
            &frames,
            1,
            &until,
            1
        )
        if vcore_last_trap_code() == 0 {
            consecutiveActiveFrames = Int(frames)
            activeUntil = until
            return
        }
        if level >= immediateActivationLevel {
            consecutiveActiveFrames = requiredActiveFrames
            extendActivity(at: timestamp)
        } else if level >= activationLevel {
            consecutiveActiveFrames += 1
            if consecutiveActiveFrames >= requiredActiveFrames {
                extendActivity(at: timestamp)
            }
        } else {
            consecutiveActiveFrames = 0
        }
    }

    func isActive(at timestamp: TimeInterval) -> Bool {
        timestamp < activeUntil
    }

    mutating func reset() {
        consecutiveActiveFrames = 0
        activeUntil = -TimeInterval.infinity
    }

    private mutating func extendActivity(at timestamp: TimeInterval) {
        activeUntil = max(activeUntil, timestamp + hangoverDuration)
    }
}
