//
//  StemPresets.swift
//  Ultramix
//
//  A stem mix dropped on a clip's intro or outro in one click: vocals only
//  for the first 16 beats, drums and bass alone for the last 32.
//
//  A preset writes nothing new: it is volume automation on the clip's stem
//  rows (Stems.swift), the same points a hand would draw there. The stems
//  the preset leaves out are silent across the stretch and come in - or go
//  out - on the beat, as a step. So the result shows in the expanded lane's
//  stem rows, can be reshaped or deleted point by point, and plays and
//  bounces through the code that already plays stem automation.
//
//  The intro is counted from the clip's first bar line that sounds: bar
//  one, or where a beatmix lets it in. The outro is counted back from the
//  last bar line that sounds: the end of the music, or where a beatmix cuts
//  the clip. A preset replaces the one put there before, so trying another,
//  or another length, never stacks them up.
//

import Foundation

/// Which stems a preset lets through; the others are silent.
nonisolated enum StemPreset: String, CaseIterable, Identifiable, Sendable {
    case vocals, vocalsDrums, drums, drumsBass, instrumental, noBass, noDrums
    /// All four: takes a preset away again.
    case full

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vocals: "Vocals Only"
        case .vocalsDrums: "Vocals + Drums"
        case .drums: "Drums Only"
        case .drumsBass: "Drums + Bass"
        case .instrumental: "Instrumental (No Vocals)"
        case .noBass: "No Bass"
        case .noDrums: "No Drums"
        case .full: "Full Song (Clear)"
        }
    }

    /// The stems that play.
    var kept: Set<Stem> {
        switch self {
        case .vocals: [.vocals]
        case .vocalsDrums: [.vocals, .drums]
        case .drums: [.drums]
        case .drumsBass: [.drums, .bass]
        case .instrumental: [.drums, .bass, .other]
        case .noBass: [.drums, .vocals, .other]
        case .noDrums: [.bass, .vocals, .other]
        case .full: Set(Stem.allCases)
        }
    }

    static let storageKey = "stemPreset"
}

/// The end of a clip a preset goes on.
nonisolated enum ClipSide: String, Sendable, CaseIterable {
    case intro, outro
}

/// How many beats of the intro or outro a preset covers.
nonisolated enum StemPresetLength: Int, CaseIterable, Identifiable, Sendable {
    case beats8 = 8, beats16 = 16, beats32 = 32

    var id: Int { rawValue }
    var beats: Int { rawValue }
    var title: String { "\(rawValue)" }

    static let storageKey = "stemPresetBeats"
}

nonisolated extension MixDocument {
    /// The stretch a preset covers on a clip, in the clip's own beats: for
    /// the intro from where the clip begins to `beats` past its first bar
    /// line that sounds, for the outro from `beats` before its last bar
    /// line that sounds to where the clip ends.
    func stemPresetRange(_ clip: Clip, side: ClipSide, beats: Int, grid: SourceGrid) throws -> ClosedRange<Double> {
        let shape = ClipGeometry(clip: clip, grid: grid)
        let anchor = Double(clip.anchorBeat)
        let bar = Double(Clip.beatsPerBar)
        let start = shape.start - anchor
        let end = shape.end - anchor
        let length = Double(beats)
        switch side {
        case .intro:
            // A beatmix lets the clip in at its first volume point; before
            // it the clip is silent, and the intro starts there.
            var sound = start
            if let first = clip.automation.volume.first, first.value <= Automation.silenceDB, first.beat > sound {
                sound = first.beat
            }
            let line = (sound / bar - 1e-9).rounded(.up) * bar
            let until = line + length
            guard until < end - 1e-6 else {
                throw EditError("The clip is shorter than \(beats) beats, so there is no room for the stem mix on its intro.")
            }
            return start...until
        case .outro:
            // The end of the music, or where a beatmix cuts the clip.
            var sound = Self.soundEnd(clip, shape, grid) - anchor
            if let last = clip.automation.volume.last, last.value <= Automation.silenceDB, last.beat < sound {
                sound = last.beat
            }
            let line = (sound / bar + 1e-9).rounded(.down) * bar
            let from = line - length
            guard from > start + 1e-6 else {
                throw EditError("The clip is shorter than \(beats) beats, so there is no room for the stem mix on its outro.")
            }
            return from...end
        }
    }

    /// Puts a stem preset on a clip's intro or outro, `beats` long, in place
    /// of the one there. Refused on a locked clip, whose automation stays as
    /// it is, and on a clip too short for it.
    mutating func applyStemPreset(_ id: UUID, preset: StemPreset, side: ClipSide, beats: Int,
                                  grids: GridLookup) throws {
        guard let i = index(of: id) else { return }
        guard let grid = grids(clips[i].trackID) else {
            throw EditError("That track has no beatgrid yet - wait for its analysis to finish.")
        }
        guard !clips[i].locked else {
            throw EditError("The clip is locked, so its automation cannot be changed. Unlock it first.")
        }
        let range = try stemPresetRange(clips[i], side: side, beats: beats, grid: grid)
        let rest = AutomationKind.volume.restValue
        let silent = Automation.silenceDB

        for stem in Stem.allCases {
            var nodes = clips[i].parts[stem].automation.volume
            switch side {
            case .intro:
                nodes = Self.withoutIntroPreset(nodes)
                nodes.removeAll { $0.beat <= range.upperBound + 1e-9 }
                if !preset.kept.contains(stem) {
                    nodes = [
                        AutomationNode(beat: range.lowerBound, value: silent),
                        AutomationNode(beat: range.upperBound, value: silent),
                        AutomationNode(beat: range.upperBound, value: rest),
                    ] + nodes
                }
            case .outro:
                nodes = Self.withoutOutroPreset(nodes)
                nodes.removeAll { $0.beat >= range.lowerBound - 1e-9 }
                if !preset.kept.contains(stem) {
                    // From wherever the stem's own curve has it, unless that
                    // is silence already.
                    let level = nodes.last.map { $0.value <= silent ? rest : $0.value } ?? rest
                    nodes += [
                        AutomationNode(beat: range.lowerBound, value: level),
                        AutomationNode(beat: range.lowerBound, value: silent),
                    ]
                }
            }
            clips[i].parts[stem].automation.setNodes(.volume, nodes)
        }
    }

    /// A stem's volume points less an intro preset's three at their head:
    /// silent, silent, and up on the same beat.
    static func withoutIntroPreset(_ nodes: [AutomationNode]) -> [AutomationNode] {
        guard nodes.count >= 3, nodes[0].value <= Automation.silenceDB, nodes[1].value <= Automation.silenceDB,
              nodes[2].value > Automation.silenceDB, abs(nodes[2].beat - nodes[1].beat) < 1e-9 else { return nodes }
        return Array(nodes.dropFirst(3))
    }

    /// A stem's volume points less an outro preset's two at their tail: a
    /// level and silence on the same beat.
    static func withoutOutroPreset(_ nodes: [AutomationNode]) -> [AutomationNode] {
        guard nodes.count >= 2 else { return nodes }
        let (level, cut) = (nodes[nodes.count - 2], nodes[nodes.count - 1])
        guard cut.value <= Automation.silenceDB, level.value > Automation.silenceDB,
              abs(cut.beat - level.beat) < 1e-9 else { return nodes }
        return Array(nodes.dropLast(2))
    }

    /// Which stems a clip's intro or outro plays, as far as its stems'
    /// volume points say: the preset there, for the inspector to show. Nil
    /// when the points are not a preset's.
    func stemPreset(on clip: Clip, side: ClipSide) -> StemPreset? {
        let silenced = Set(Stem.allCases.filter { stem in
            let nodes = clip.parts[stem].automation.volume
            switch side {
            case .intro: return Self.withoutIntroPreset(nodes).count != nodes.count
            case .outro: return Self.withoutOutroPreset(nodes).count != nodes.count
            }
        })
        let kept = Set(Stem.allCases).subtracting(silenced)
        return StemPreset.allCases.first { $0.kept == kept }
    }
}
