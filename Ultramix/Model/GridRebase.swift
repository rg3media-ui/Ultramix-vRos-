//
//  GridRebase.swift
//  Ultramix
//
//  A song's clips kept where they were put when its grid is read again.
//
//  A clip stands on the timeline by its song's bar one (`anchorBeat`). When
//  an analysis finds bar one somewhere else - a newer analyser at launch,
//  Analyse Again - the song slid under every clip of it by that much: a
//  song whose bar one went from 0:39 to its start played eighty beats late
//  in a mix saved the week before, a hole where it used to come in.
//
//  What a new bar one means depends on how far it moved. By whole bars, the
//  bars are where they were and only their numbers changed: the clip's
//  anchor goes with them, and what it holds in its own beats - points,
//  movements, the bars of its mixes - goes the other way by as much, so
//  everything plays where it played. What is left over, a beat or two or a
//  fraction of one, is the correction itself - the one that was really the
//  two, lines that sat between the beats - and that is meant to be heard:
//  the song moves under the clip to stand on the mix's bars, as it did.
//
//  For that a mix has to know the grid it was made on. An open mix is told
//  by the session; a saved one carries each song's tempo and bar one beside
//  its path (`TrackReference.grid`) and is put right as it opens. A mix
//  saved before there was such a stamp has none, and opens as it always did.
//
//  A changed tempo is left alone here: beats are then a different length,
//  and a clip's trims and points mean something else altogether.
//

import Foundation

/// The grid a mix was made on, for one song.
nonisolated struct GridStamp: Codable, Sendable, Equatable {
    var bpm: Double
    var firstBeatSeconds: Double

    init(bpm: Double, firstBeatSeconds: Double) {
        self.bpm = bpm
        self.firstBeatSeconds = firstBeatSeconds
    }

    init(_ grid: SourceGrid) {
        self.init(bpm: grid.bpm, firstBeatSeconds: grid.firstBeatSeconds)
    }
}

nonisolated extension ClipAutomation {
    /// Everything moved by `beats` in the clip's own time.
    func moved(byBeats beats: Double) -> ClipAutomation {
        guard beats != 0 else { return self }
        var result = self
        func shift(_ nodes: [AutomationNode]) -> [AutomationNode] {
            nodes.map { var node = $0; node.beat += beats; return node }
        }
        result.volume = shift(volume)
        result.pan = shift(pan)
        result.lowPass = shift(lowPass)
        result.highPass = shift(highPass)
        result.gestures = gestures.map { var gesture = $0; gesture.start += beats; gesture.end += beats; return gesture }
        result.transitions = transitions.map { var mark = $0; mark.start += beats; mark.end += beats; return mark }
        return result
    }
}

nonisolated extension MixDocument {
    /// How many beats a clip's anchor follows a bar one that moved from
    /// `old` to `grid`: the whole bars of the move. 0 when the tempo
    /// changed too, the song is warped, or bar one moved by less than half
    /// a bar.
    static func barsMoved(from old: GridStamp, to grid: SourceGrid) -> Int {
        guard old.bpm > 0, abs(old.bpm - grid.bpm) < 1e-9, !grid.isWarped,
              old.firstBeatSeconds.isFinite, grid.firstBeatSeconds.isFinite else { return 0 }
        let beats = (grid.firstBeatSeconds - old.firstBeatSeconds) * grid.bpm / 60
        let bar = Double(Clip.beatsPerBar)
        return Int((beats / bar).rounded() * bar)
    }

    /// Keeps the clips of the track `id` where they were when its bar one
    /// moved from `old` to `grid` (see the top of this file). Returns
    /// whether anything changed.
    @discardableResult
    mutating func rebase(track id: UUID, from old: GridStamp, to grid: SourceGrid) -> Bool {
        let shift = Self.barsMoved(from: old, to: grid)
        guard shift != 0 else { return false }
        var changed = false
        for i in clips.indices where clips[i].trackID == id {
            clips[i].anchorBeat += shift
            clips[i].automation = clips[i].automation.moved(byBeats: Double(-shift))
            for stem in Stem.allCases {
                clips[i].parts[stem].automation = clips[i].parts[stem].automation.moved(byBeats: Double(-shift))
            }
            changed = true
        }
        return changed
    }
}
