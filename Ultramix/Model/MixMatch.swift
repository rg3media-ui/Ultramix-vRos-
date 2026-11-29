//
//  MixMatch.swift
//  Ultramix
//
//  Which records go with the one playing: near enough in tempo to be
//  beatmixed without the stretch being heard, and in a key that sits with
//  its key.
//
//  Keys go by the Camelot wheel, as the library shows them. Next to a key
//  sit the same key, its relative major or minor (the same number, the other
//  letter) and the keys a fifth up and down (the same letter, the number one
//  higher or lower, round the twelve). Those share six or all seven of their
//  notes; anything further shares fewer and is left to the ear.
//
//  A rule of thumb, not a judgement: two records in fitting keys can still
//  clash, and two that do not fit on paper can work. It narrows a long list
//  to the ones worth auditioning first.
//

import Foundation

nonisolated enum MixMatch {
    /// How far apart two tempos may lie, as a share of the reference: 6 %
    /// is about what a turntable's pitch fader reaches, and where a stretch
    /// starts to be heard.
    static let tempoReach = 0.06

    /// What a record is matched against: the tempo and key of the one it
    /// would be mixed out of, as that one plays.
    struct Reference: Equatable, Sendable {
        var bpm: Double
        var key: MusicalKey?
    }

    static func keysFit(_ a: MusicalKey, _ b: MusicalKey) -> Bool {
        let steps = abs(a.camelotNumber - b.camelotNumber)
        let apart = min(steps, 12 - steps)
        return a.minor == b.minor ? apart <= 1 : apart == 0
    }

    /// Within `tempoReach`, at the tempo itself or at half or double it - a
    /// record at 87 goes with one at 174.
    static func temposFit(_ bpm: Double, _ reference: Double) -> Bool {
        guard bpm > 0, reference > 0 else { return false }
        return [0.5, 1, 2].contains { abs(bpm * $0 - reference) <= tempoReach * reference }
    }

    /// Whether a track goes with the reference: its tempo within reach, and
    /// its key fitting - a track or reference without a key is not held
    /// back by it, since nothing is known against it.
    static func fits(bpm: Double?, key: MusicalKey?, _ reference: Reference) -> Bool {
        guard let bpm, temposFit(bpm, reference.bpm) else { return false }
        guard let key, let other = reference.key else { return true }
        return keysFit(key, other)
    }
}
