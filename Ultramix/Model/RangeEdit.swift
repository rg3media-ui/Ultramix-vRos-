//
//  RangeEdit.swift
//  Ultramix
//
//  A stretch of a clip picked on the timeline, and what can be done with it:
//  copied, cut, pasted, deleted, repeated, split off or cropped to.
//
//  A clip is taken hold of in two ways. Its title strip moves it, as the
//  whole clip always did. Its body is time: a drag there marks a stretch, in
//  whole beats, and the stretch is what Copy, Cut and Delete mean. That is
//  how an arrangement is worked in a DAW, and it keeps the hand where the
//  work is - no tool to change, no trip to a menu bar.
//
//  Nothing here is new machinery. A stretch is cut out with the split that
//  B always made (`splitClip`), so both sides keep their bar lines, their
//  tempo and their automation; a copy is a clip like any other, trimmed to
//  the stretch, which is what a split leaves anyway.
//
//  The filter sweeps at the end are the low-pass and high-pass points a hand
//  would draw over an intro or an outro, written in one go.
//

import Foundation

/// A stretch of one clip, in timeline beats.
nonisolated struct ClipRange: Sendable, Equatable {
    var clip: UUID
    var start: Double
    var end: Double

    var length: Double { end - start }
}

/// What Copy holds: a clip trimmed to the stretch that was copied, and the
/// timeline beats it lay on.
nonisolated struct ClipClipboard: Sendable, Equatable {
    var clip: Clip
    var start: Double
    var end: Double

    var length: Double { end - start }
}

nonisolated extension MixDocument {
    /// A range as it can be used: its ends in order, on whole beats - a
    /// split is made on a whole beat - and inside the clip. Nil when less
    /// than a beat of it lies on the clip, or the clip is gone.
    func heldRange(_ range: ClipRange, grids: GridLookup) -> ClipRange? {
        guard let i = index(of: range.clip), let shape = geometry(clips[i], grids) else { return nil }
        let start = max(min(range.start, range.end).rounded(), shape.start)
        let end = min(max(range.start, range.end).rounded(), shape.end)
        guard end - start >= 1 - 1e-9 else { return nil }
        return ClipRange(clip: range.clip, start: start, end: end)
    }

    /// Splits the clip at both ends of the range and returns the id of the
    /// piece between them. An end that lies on the clip's own edge needs no
    /// split; a range over the whole clip returns the clip itself.
    @discardableResult
    mutating func isolate(_ range: ClipRange, grids: GridLookup) throws -> UUID {
        guard let held = heldRange(range, grids: grids), let i = index(of: held.clip),
              let shape = geometry(clips[i], grids) else {
            throw EditError("Select at least a beat inside the clip.")
        }
        guard !clips[i].looping else {
            throw EditError("Turn looping off before taking a piece out of the clip.")
        }
        var result = self
        if shape.bodyEnd - held.end >= Clip.minimumBeats {
            try result.splitClip(held.clip, at: held.end, grids: grids)
        }
        var piece = held.clip
        if held.start - shape.bodyStart >= Clip.minimumBeats {
            piece = try result.splitClip(held.clip, at: held.start, grids: grids)
        }
        self = result
        return piece
    }

    /// The range as a clip of its own, for the clipboard. The mix is not
    /// changed. A transition's bar is not copied: it belongs to the overlap
    /// it was written over, and the copy goes somewhere else.
    func copied(_ range: ClipRange, grids: GridLookup) throws -> ClipClipboard {
        var scratch = self
        let piece = try scratch.isolate(range, grids: grids)
        guard let i = scratch.index(of: piece), let shape = scratch.geometry(scratch.clips[i], grids) else {
            throw EditError("That stretch cannot be copied.")
        }
        var clip = scratch.clips[i]
        clip.automation.transitions = []
        clip.locked = false
        return ClipClipboard(clip: clip, start: shape.start, end: shape.end)
    }

    /// Takes the range out of the clip and leaves the gap: what is before
    /// and after stays where it is, on its bar lines.
    mutating func deleteRange(_ range: ClipRange, grids: GridLookup) throws {
        var result = self
        let piece = try result.isolate(range, grids: grids)
        result.removeClips([piece], grids: grids)
        self = result
    }

    /// Takes the range out of the clip and closes the gap: the rest of the
    /// clip, and every clip that starts after the range on any lane, move
    /// left by its length - the song gets shorter and the mix after it
    /// follows, its transitions as they were. What chopping a verse out
    /// of a song means. Refused if a locked clip would have to move, or a
    /// clip on another lane is in the way.
    mutating func deleteRangeClosingGap(_ range: ClipRange, grids: GridLookup) throws {
        guard let held = heldRange(range, grids: grids), let clip = clips.first(where: { $0.id == held.clip }) else {
            throw EditError("Select at least a beat inside the clip.")
        }
        var result = self
        let piece = try result.isolate(held, grids: grids)
        result.removeClips([piece], grids: grids)
        let shift = Int(held.length.rounded())
        // The rest of this clip, which now starts where the range ended, and
        // everything after it on every lane.
        let followers = Set(result.clips.compactMap { other -> UUID? in
            guard let shape = result.geometry(other, grids) else { return nil }
            let sameRest = other.trackID == clip.trackID && other.lane == clip.lane && abs(shape.start - held.end) < 1e-6
            return sameRest || shape.start >= held.end - 1e-6 ? other.id : nil
        })
        if !followers.isEmpty, shift > 0 {
            do {
                try result.nudgeClips(followers, byBeats: -shift, grids: grids)
            } catch {
                throw EditError("The rest of the mix cannot move back to close the gap - a clip is locked or in the way. Use Delete, Leave Gap.")
            }
        }
        self = result
    }

    /// Trims the clip to the range: everything outside it is hidden, as a
    /// trim hides it, and can be dragged back out.
    mutating func cropToRange(_ range: ClipRange, grids: GridLookup) throws {
        guard let held = heldRange(range, grids: grids) else {
            throw EditError("Select at least a beat inside the clip.")
        }
        var result = self
        try result.trimClip(held.clip, edge: .end, to: held.end, grids: grids)
        try result.trimClip(held.clip, edge: .start, to: held.start, grids: grids)
        self = result
    }

    /// Puts a copied stretch into the mix with its start on `beat` (a whole
    /// beat; the caller snaps it), on `lane` if there is room there and on
    /// the first lane with room otherwise. Returns the new clip's id.
    @discardableResult
    mutating func paste(_ board: ClipClipboard, atBeat beat: Double, lane: Int? = nil,
                        grids: GridLookup) throws -> UUID {
        let shift = Int((beat - board.start).rounded())
        let source = board.clip
        let first = min(max(lane ?? source.lane, 0), laneCount - 1)
        let lanes = [first] + (0..<laneCount).filter { $0 != first }
        for candidate in lanes {
            var copy = Clip(trackID: source.trackID, lane: candidate, anchorBeat: source.anchorBeat + shift,
                            tempoAnchorBeat: source.tempoAnchorBeat + shift, targetBPM: source.targetBPM,
                            rampStartBeat: source.rampStartBeat.map { $0 + shift },
                            trimStart: source.trimStart, trimEnd: source.trimEnd, muted: source.muted,
                            gainDB: source.gainDB, keyShift: source.keyShift, fineTune: source.fineTune,
                            parts: source.parts, automation: source.automation)
            // Off the beat by as much as it was: a paste moves by whole beats.
            copy.offset = source.offset
            if fits(copy, grids) {
                clips.append(copy)
                return copy.id
            }
        }
        throw EditError(board.start + Double(shift) < 0 ? "There is no room before the start of the mix."
                                                 : "No lane has room to paste there.")
    }

    /// Repeats the range directly after itself, on its own lane if the clip
    /// ends there and on another lane otherwise. Returns the new clip's id.
    @discardableResult
    mutating func duplicateRange(_ range: ClipRange, grids: GridLookup) throws -> UUID {
        let board = try copied(range, grids: grids)
        guard let lane = index(of: range.clip).map({ clips[$0].lane }) else {
            throw EditError("That clip is gone.")
        }
        return try paste(board, atBeat: board.end, lane: lane, grids: grids)
    }
}

// MARK: - Filter sweeps

/// A filter opening over a clip's intro, or closing over its outro.
nonisolated enum FilterSweep: String, CaseIterable, Identifiable, Sendable {
    case highPass, lowPass

    var id: String { rawValue }
    var kind: AutomationKind { self == .highPass ? .highPass : .lowPass }

    var title: String { self == .highPass ? "High-Pass" : "Low-Pass" }

    /// The value at the closed end of the sweep, in the kind's own units -
    /// as far as the transitions' own "thin quickly" and "close gently" go.
    var closed: Double { self == .highPass ? 0.6 : 0.25 }
}

nonisolated extension MixDocument {
    /// Writes a filter sweep over a clip's intro or outro, `beats` long, on
    /// the same bar lines a stem preset counts from (`stemPresetRange`): on
    /// the intro the filter opens from closed to out of the circuit, on the
    /// outro it closes. The points of that kind already there are replaced.
    mutating func applyFilterSweep(_ id: UUID, sweep: FilterSweep, side: ClipSide, beats: Int,
                                   grids: GridLookup) throws {
        guard let i = index(of: id) else { return }
        guard let grid = grids(clips[i].trackID) else {
            throw EditError("That track has no beatgrid yet - wait for its analysis to finish.")
        }
        guard !clips[i].locked else {
            throw EditError("The clip is locked, so its automation cannot be changed. Unlock it first.")
        }
        let range = try stemPresetRange(clips[i], side: side, beats: beats, grid: grid)
        let kind = sweep.kind
        let open = kind.restValue
        let margin = Self.crossfadeGuard
        var nodes = clips[i].automation.nodes(kind)
        switch side {
        case .intro:
            // From the clip's first sound, closed, to the bar line where the
            // intro ends, open. A filter is out of the circuit before its
            // first point, so the first point sits on the clip's start.
            let from = range.upperBound - Double(beats)
            nodes.removeAll { $0.beat <= range.upperBound + margin }
            nodes += [
                AutomationNode(beat: range.lowerBound, value: sweep.closed),
                AutomationNode(beat: from, value: sweep.closed),
                AutomationNode(beat: range.upperBound, value: open),
            ]
        case .outro:
            let until = range.lowerBound + Double(beats)
            nodes.removeAll { $0.beat >= range.lowerBound - margin }
            nodes += [
                AutomationNode(beat: range.lowerBound, value: open),
                AutomationNode(beat: until, value: sweep.closed),
            ]
        }
        clips[i].automation.setNodes(kind, nodes)
    }
}
