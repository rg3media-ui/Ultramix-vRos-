//
//  MixStructure.swift
//  Ultramix
//
//  Where a record's intro ends and its outro begins, and the beatmix that
//  follows from the two: Smart Mix.
//
//  A beatmix of a fixed length starts at the incoming record's bar one and
//  ends on the outgoing record's last bar line, whatever the two records do
//  there. That is right when the outro is as long as the beatmix and wrong
//  otherwise: sixteen beats over a record that still plays at full level,
//  or over the last seconds of a fade that nobody hears any more.
//
//  The structure is read from the loudness profile the library already
//  keeps (Loudness.swift), a bar at a time from bar one. "Full" is the
//  record's own loud level - the 70th percentile of its bars - less a few
//  dB. The intro is what comes before the first four bars at that level;
//  the outro what comes after the last four. The outro ends where the level
//  has dropped too far to mix against: a fade's last bars are not counted.
//
//  It is loudness, not a reading of the arrangement. A record that starts
//  or ends at full level has no intro or outro in this sense, and a quiet
//  breakdown in the first or last minute can be taken for one. The length
//  that results is an ordinary beatmix, moved and replaced like any other.
//

import Foundation

/// A record's intro and outro, in beats from its bar one.
nonisolated struct TrackStructure: Sendable, Equatable {
    /// Beats from bar one to the first bar at full level; 0 when the record
    /// starts at full level.
    var introBeats: Int
    /// The beat the outro begins on; nil when the record ends at full level.
    var outroStartBeat: Int?
    /// The beat the outro stops being loud enough to mix against - a bar
    /// line at or before the end of the music.
    var outroEndBeat: Int?

    /// How long the outro is; 0 when there is none.
    var outroBeats: Int {
        guard let start = outroStartBeat, let end = outroEndBeat else { return 0 }
        return max(0, end - start)
    }

    /// How far under the record's loud level a bar may be and still count
    /// as full. Taking the bass out of a dance record costs about this much.
    static let fullDropDB = 3.0
    /// Under this, a bar is the tail of a fade: nothing to mix against.
    static let tailDropDB = 12.0
    /// The four bars that have to be full together, so one loud fill in an
    /// intro is not taken for its end.
    static let windowBars = 4
    /// Phrases are counted in two bars: an intro of 8, 16, 24 … beats.
    static let stepBars = 2
    /// The longest intro looked for, in bars.
    static let longestBars = 32
    /// Shorter than this and there is no telling intro from song.
    static let fewestBars = 16

    /// Reads the structure from a loudness profile's hops
    /// (`LoudnessProfile.hops`, mean power per 100 ms) and the record's
    /// grid. Nil when the record is too short or has no usable tempo.
    static func analyse(hops: [Float], grid: SourceGrid, hopSeconds: Double = 0.1) -> TrackStructure? {
        guard grid.bpm.isFinite, grid.bpm > 0, hopSeconds > 0, !hops.isEmpty else { return nil }
        let barSeconds = 60 / grid.bpm * Double(Clip.beatsPerBar)
        let first = max(grid.firstBeatSeconds, 0)
        let measured = Double(hops.count) * hopSeconds
        let endSeconds = min(grid.soundEndSeconds ?? grid.durationSeconds, grid.durationSeconds, measured)
        // A warped track's bars are where its markers put them (Warp.swift):
        // counted and timed along the bent grid.
        let map = grid.isWarped ? grid.warpMap : nil
        let span = map.map { $0.beat(atSeconds: endSeconds) / Double(Clip.beatsPerBar) } ?? (endSeconds - first) / barSeconds
        guard span.isFinite, span >= Double(fewestBars), span < 100_000 else { return nil }
        let bars = Int((span + 1e-6).rounded(.down))
        func barStart(_ bar: Int) -> Double {
            map?.seconds(atBeat: Double(bar * Clip.beatsPerBar)) ?? first + Double(bar) * barSeconds
        }

        // Each bar's level in dB: the mean power of the hops it covers.
        var level = [Double](repeating: -100, count: bars)
        for bar in 0..<bars {
            let from = min(max(0, Int(barStart(bar) / hopSeconds)), hops.count - 1)
            let to = min(max(from + 1, Int(barStart(bar + 1) / hopSeconds)), hops.count)
            var sum = 0.0
            for hop in from..<to { sum += Double(hops[hop]) }
            level[bar] = 10 * log10(max(sum / Double(to - from), 1e-10))
        }
        let sorted = level.sorted()
        let body = sorted[min(bars - 1, Int(Double(bars) * 0.7))]
        let full = body - fullDropDB

        func mean(_ range: Range<Int>) -> Double {
            range.reduce(0.0) { $0 + level[$1] } / Double(range.count)
        }

        // The intro ends on the first phrase line whose bar is full and
        // whose four bars are full together.
        var introBars = 0
        var bar = 0
        while bar <= longestBars, bar + windowBars <= bars {
            if level[bar] >= full, mean(bar..<(bar + windowBars)) >= full {
                introBars = bar
                break
            }
            bar += stepBars
        }

        // The outro: back from the last bar that is still loud enough to
        // mix against, to the last phrase line with four full bars before it.
        var structure = TrackStructure(introBeats: introBars * Clip.beatsPerBar)
        guard let lastLoud = level.lastIndex(where: { $0 >= body - tailDropDB }) else { return structure }
        let end = lastLoud + 1
        var line = end - end % stepBars
        while line >= windowBars {
            if level[line - 1] >= full, mean((line - windowBars)..<line) >= full { break }
            line -= stepBars
        }
        guard line >= windowBars else { return structure }
        let outroEnd = end - (end - line) % stepBars
        if outroEnd - line >= stepBars {
            structure.outroStartBeat = line * Clip.beatsPerBar
            structure.outroEndBeat = outroEnd * Clip.beatsPerBar
        }
        return structure
    }

    init(introBeats: Int, outroStartBeat: Int? = nil, outroEndBeat: Int? = nil) {
        self.introBeats = introBeats
        self.outroStartBeat = outroStartBeat
        self.outroEndBeat = outroEndBeat
    }
}

/// How the model reaches a track's structure without depending on the
/// library, as `GridLookup` reaches its grid. Nil while the track's loudness
/// has not been measured, or when it has no structure to read.
typealias StructureLookup = (UUID) -> TrackStructure?

nonisolated extension BeatmixLength {
    /// What a side counts as when it has no intro or outro to go by.
    static let smartDefaultBeats = 16

    /// The beatmix for an incoming intro and an outgoing outro, each in
    /// beats and 0 when the record has none: the longest of 8, 16, 32 and
    /// 64 that fits in both, so neither record's full part is mixed over.
    static func smart(intro: Int, outro: Int) -> BeatmixLength {
        let room = min(intro > 0 ? intro : smartDefaultBeats, outro > 0 ? outro : smartDefaultBeats)
        let choices: [BeatmixLength] = [.beats64, .beats32, .beats16, .beats8]
        return choices.first { $0.beats <= room } ?? .beats8
    }
}

nonisolated extension MixDocument {
    /// The Smart Mix a track would get at the end of this mix: how long,
    /// and - when the outgoing record's outro ends before its last bar line
    /// - the timeline beat it ends on. Nil for the first track of a mix.
    func smartBeatmix(trackID: UUID, grid: SourceGrid, structures: StructureLookup,
                      grids: GridLookup) -> (length: BeatmixLength, endingAt: Int?)? {
        func lookup(_ id: UUID) -> SourceGrid? { id == trackID ? grid : grids(id) }
        let placed = clips.enumerated().compactMap { index, clip -> (index: Int, end: Double)? in
            guard let clipGrid = lookup(clip.trackID) else { return nil }
            return (index, Self.soundEnd(clip, ClipGeometry(clip: clip, grid: clipGrid), clipGrid))
        }
        guard let last = placed.max(by: { $0.end < $1.end || ($0.end == $1.end && $0.index < $1.index) })
        else { return nil }
        let outgoing = clips[last.index]
        let intro = structures(trackID)?.introBeats ?? 0

        // A looping or shortened clip no longer ends where its record does:
        // its outro is not the record's, and the mix ends where the clip does.
        var outro = 0
        var endingAt: Int?
        if !outgoing.looping, outgoing.trimEnd == 0, let structure = structures(outgoing.trackID),
           let outroStart = structure.outroStartBeat, let outroEnd = structure.outroEndBeat {
            let end = outgoing.anchorBeat + outroEnd
            // Only an end inside the clip's sound is one; a tempo corrected
            // since the loudness was measured can put it past the end.
            if Double(end) <= last.end + 1e-6, Double(outgoing.anchorBeat + outroStart) < last.end {
                outro = structure.outroBeats
                endingAt = end
            }
        }
        return (BeatmixLength.smart(intro: intro, outro: outro), endingAt)
    }

    /// Places a track at the end of the mix with a Smart Mix into it: the
    /// beatmix `smartBeatmix` works out, written as any beatmix is. When
    /// that one has no room - a short record, a lane taken - the track goes
    /// in with `fallback` on the last bar line instead, as it did before
    /// there was a Smart Mix. Returns the new clip's id.
    @discardableResult
    mutating func addClipSmart(trackID: UUID, grid: SourceGrid, structures: StructureLookup,
                               fallback: BeatmixLength = .beats16, grids: GridLookup,
                               stepTempo: Bool = false) throws -> UUID {
        guard let smart = smartBeatmix(trackID: trackID, grid: grid, structures: structures, grids: grids) else {
            return try addClip(trackID: trackID, grid: grid, grids: grids)
        }
        var attempt = self
        if let id = try? attempt.addClip(trackID: trackID, grid: grid, beatmix: smart.length, grids: grids,
                                         stepTempo: stepTempo, endingAt: smart.endingAt) {
            self = attempt
            return id
        }
        return try addClip(trackID: trackID, grid: grid, beatmix: fallback, grids: grids, stepTempo: stepTempo)
    }
}
