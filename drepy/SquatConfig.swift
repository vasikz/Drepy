//
//  SquatConfig.swift
//  drepy
//
//  Created by Vasicek on 19/11/2026.
//


import Foundation
import CoreGraphics

// Direct port of the thresholds and logic from drepy.py

enum SquatConfig {
    static let upAngle = 150.0            // standing upright
    static let downAngle = 90.0           // squat depth reached
    static let minRepTime = 0.40          // minimum ascent duration for a valid rep
    static let minTimeBetweenReps = 0.70  // minimum delay between reps
    static let startupDelay = 2.5         // setup grace period (seconds)
}

/// Interior angle at point `b` between `a` and `c`, in degrees [0, 180].
func calculateAngle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Double {
    let bax = Double(a.x - b.x), bay = Double(a.y - b.y)
    let bcx = Double(c.x - b.x), bcy = Double(c.y - b.y)
    let nba = (bax * bax + bay * bay).squareRoot()
    let nbc = (bcx * bcx + bcy * bcy).squareRoot()
    if nba < 1e-6 || nbc < 1e-6 { return 180.0 }
    let cosine = max(-1.0, min(1.0, (bax * bcx + bay * bcy) / (nba * nbc)))
    return acos(cosine) * 180.0 / Double.pi
}

/// Velocity-based fatigue engine: only rises when the upward (ascent) phase gets slower.
final class FatiguePredictor {
    private(set) var baselineAscent: Double?
    private(set) var fatiguePercent = 0.0
    private(set) var isUnlocked = false
    private var ascentHistory: [Double] = []
    private var fastestSamples: [Double] = []

    /// Returns true on the rep that triggers the unlock.
    @discardableResult
    func recordRep(repNum: Int, ascent: Double) -> Bool {
        ascentHistory.append(ascent)

        // Baseline from the first 3 reps
        if repNum <= 3 {
            fastestSamples.append(ascent)
            baselineAscent = median(fastestSamples)
            fatiguePercent = 12.0
            return false
        }

        var base = baselineAscent ?? ascent
        if ascent < base {
            base = 0.6 * base + 0.4 * ascent
            baselineAscent = base
        }

        let baseline = max(0.35, base)
        let slowdown = (ascent - baseline) / baseline

        if slowdown <= 0.15 {
            fatiguePercent = 15.0
        } else if slowdown <= 0.40 {
            fatiguePercent = 20.0 + ((slowdown - 0.15) / 0.25) * 25.0
        } else if slowdown <= 0.70 {
            fatiguePercent = 45.0 + ((slowdown - 0.40) / 0.30) * 35.0
        } else {
            fatiguePercent = min(100.0, 80.0 + ((slowdown - 0.70) / 0.30) * 20.0)
        }

        // Sticking-point grinder
        if ascent >= 2.2 {
            fatiguePercent = max(fatiguePercent, 92.0)
        }

        if (fatiguePercent >= 85.0 || ascent >= 2.2) && !isUnlocked {
            isUnlocked = true
            fatiguePercent = 100.0
            return true
        }
        return false
    }

    func reset() {
        baselineAscent = nil
        fatiguePercent = 0.0
        isUnlocked = false
        ascentHistory.removeAll()
        fastestSamples.removeAll()
    }

    private func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        let n = s.count
        if n == 0 { return 0 }
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2.0
    }
}

final class SquatTracker {
    enum State { case up, down }

    private(set) var repCount = 0
    private(set) var state: State = .up
    private var depthReached = false
    private var downTime: Double?
    private var lastRepFinishTime = 0.0

    func update(kneeAngle: Double?, now: Double, fatigue: FatiguePredictor) {
        guard let angle = kneeAngle, !fatigue.isUnlocked else { return }

        switch state {
        case .up:
            if angle <= SquatConfig.downAngle {
                state = .down
                depthReached = true
                downTime = now
            }
        case .down:
            if angle >= SquatConfig.upAngle {
                if depthReached, let downTime {
                    let ascent = now - downTime
                    let sinceLast = now - lastRepFinishTime
                    if ascent >= SquatConfig.minRepTime && sinceLast >= SquatConfig.minTimeBetweenReps {
                        repCount += 1
                        lastRepFinishTime = now
                        fatigue.recordRep(repNum: repCount, ascent: ascent)
                    }
                }
                state = .up
                depthReached = false
                downTime = nil
            }
        }
    }

    func reset() {
        repCount = 0
        state = .up
        depthReached = false
        downTime = nil
        lastRepFinishTime = 0.0
    }
}