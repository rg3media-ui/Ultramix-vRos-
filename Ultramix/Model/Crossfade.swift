//
//  Crossfade.swift
//  Ultramix
//
//  Automatic transitions, drawn from how the clips overlap: a clip on one lane
//  comes in while a clip on another still plays, and the transition covers
//  exactly that overlap - the user has already said how long by how far they
//  slid the clips over each other.
//
//  How it moves is a style. The plain crossfade is equal-power - in along sin,
//  out along cos - so two unrelated records keep their loudness through the
//  middle instead of dipping 3 dB as a linear crossfade does. The styles that
//  add the lane's filter or pan take the outgoing record down along the
//  smooth fade instead (TransitionMoves.swift), which has no cliff at its end. Every style is written as ordinary points on the
//  two clips, so it can be reshaped by hand afterwards.
//
//  A style owns the overlap: applying one replaces the volume, pan, low-pass
//  and high-pass points there, so switching from Tape to Soft does not leave
//  Tape's filter behind. A kind the style does not move, on a clip with
//  nothing of that kind drawn, is left alone.
//
//  Two guard points per kind, a sixty-fourth of a beat outside the overlap,
//  hold the clip's curve as it was on either side. One lies just past the
//  clip's edge, hidden like a trimmed part, so the curve stays right should
//  the clip be extended there later.
//

import Foundation

nonisolated struct Transition: Equatable, Sendable {
    let outgoing: UUID
    let incoming: UUID
    let outgoingLane: Int
    let incomingLane: Int
    /// The overlap, in timeline beats.
    let start: Double
    let end: Double
}

nonisolated enum TransitionStyle: String, CaseIterable, Identifiable, Sendable {
    case crossfade, soft, tape, air, underwater, telephone, stereoDrift, stereoHandoff, filterReveal
    /// These also move the two records' stems (BassSwap.swift).
    case bassSwap, vocalHandoff, stemBlend
    /// The outgoing song down to its vocals (and drums) over the next one's
    /// intro, then a hard cut (BassSwap.swift).
    case vocalsOut, vocalsDrumsOut

    var id: String { rawValue }

    var title: String {
        switch self {
        case .crossfade: "Crossfade"
        case .soft: "Soft Fade"
        case .tape: "Tape Fade"
        case .air: "Air Fade"
        case .underwater: "Underwater"
        case .telephone: "Telephone"
        case .stereoDrift: "Stereo Drift"
        case .stereoHandoff: "Stereo Handoff"
        case .filterReveal: "Filter Reveal"
        case .bassSwap: "Bass Swap"
        case .vocalHandoff: "Vocal Handoff"
        case .stemBlend: "Stem Blend"
        case .vocalsOut: "Vocals Out"
        case .vocalsDrumsOut: "Vocals + Drums Out"
        }
    }

    var summary: String {
        switch self {
        case .crossfade: "Equal power: the loudness stays level through the middle."
        case .soft: "A straight fade down and up - the classic, unobtrusive handover."
        case .tape: "The outgoing song gets quieter and darker, as if it walked away."
        case .air: "The outgoing song loses its bass while it fades - for a next song that starts on a strong beat."
        case .underwater: "The outgoing song sinks under a low-pass and leaves late, while the next one comes up slowly."
        case .telephone: "The outgoing song thins to a small band - bass and treble cut - then fades."
        case .stereoDrift: "The outgoing song drifts to the left as it fades; the next one stays in the centre."
        case .stereoHandoff: "The outgoing song moves from the centre to the left, the next one comes in from the right to the centre."
        case .filterReveal: "The outgoing song fades while the next one opens up from a deep low-pass."
        case .bassSwap: "Both songs play together and swap basslines in the middle: the next one comes in without its bass, then takes over the low end while the outgoing one loses its own. Uses the stems."
        case .vocalHandoff: "The next song comes in as an instrumental; its vocals only start once the outgoing song is gone, so two singers never clash. Uses the stems."
        case .stemBlend: "The club blend: both songs play together, the basslines swap in the middle, and the next song's vocals wait until the outgoing song is gone. Uses the stems."
        case .vocalsOut: "The next song's intro plays in full while the outgoing song is down to its vocals alone, then a hard cut. Uses the stems."
        case .vocalsDrumsOut: "The next song's intro plays in full while the outgoing song is down to its vocals and drums, then a hard cut. Uses the stems."
        }
    }

    /// One side of the transition: per kind, the value at `t` - 0 at the
    /// start of the overlap, 1 at its end. Volume is a gain from 0 to 1 of
    /// the lane's full level; pan and the filters are in their own units. A kind
    /// that is missing is not moved. Made of the style's moves
    /// (TransitionMoves.swift), which a custom transition chooses one by one.
    func recipe(incoming: Bool) -> [AutomationKind: (Double) -> Double] {
        moves.recipe(incoming: incoming)
    }
}

nonisolated extension MixDocument {
    /// Segments per movement, at most: five points, ends included.
    static let crossfadeSteps = 4
    static let crossfadeGuard = 1.0 / 64
    /// A point every this many beats, up to `crossfadeSteps` segments - few
    /// enough that reshaping a fade is one drag - plus one where a shape
    /// turns between them.
    static let crossfadeSpacing = 8.0

    /// Where a movement over `length` beats is written, as fractions of it:
    /// every `crossfadeSpacing` beats, at least the two ends and the middle,
    /// at most `crossfadeSteps` segments - and wherever the shape turns
    /// between those: the knee of a late fade, the top of a quick rise, the
    /// start of a tail.
    ///
    /// A segment is bent through the shape's own value half way along it
    /// when it is written (`write`), so a curve that is one sweep - a
    /// smooth or equal-power fade - needs no point of its own there; only a
    /// shape the bent segment cannot follow gets one.
    static func crossfadeTimes(length: Double, _ value: (Double) -> Double) -> [Double] {
        let steps = min(crossfadeSteps, max(2, Int((length / crossfadeSpacing).rounded())))
        var times = (0...steps).map { Double($0) / Double(steps) }
        for knee in [0.25, 0.4, 0.5, 0.75, 0.875] where !times.contains(where: { abs($0 - knee) < 1e-9 }) {
            guard let after = times.firstIndex(where: { $0 > knee }), after > 0 else { continue }
            let (a, b) = (times[after - 1], times[after])
            let (from, to) = (value(a), value(b))
            // The segment as it will be bent: through the middle's value.
            var along = (knee - a) / (b - a)
            if abs(to - from) > 1e-9 {
                let share = (value((a + b) / 2) - from) / (to - from)
                if share > 0.02, share < 0.98 { along = pow(along, log(share) / log(0.5)) }
            }
            if abs(value(knee) - (from + (to - from) * along)) > 0.02 { times.insert(knee, at: after) }
        }
        return times
    }

    /// Every place where one clip hands over to another on a different
    /// lane, in timeline order. A clip that starts and ends inside another
    /// is an overlay, not a transition, and is left alone.
    func transitions(_ grids: GridLookup) -> [Transition] {
        let placed = clips.compactMap { clip in geometry(clip, grids).map { (clip, $0) } }
        var result: [Transition] = []
        for (outgoing, out) in placed {
            for (incoming, into) in placed where incoming.lane != outgoing.lane {
                guard into.start > out.start + 1e-6, into.start < out.end - 1e-6, into.end > out.end + 1e-6 else { continue }
                result.append(Transition(outgoing: outgoing.id, incoming: incoming.id,
                                         outgoingLane: outgoing.lane, incomingLane: incoming.lane,
                                         start: into.start, end: out.end))
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    /// Writes `style` over every transition that involves one of `ids`, or
    /// over every transition when `ids` is nil. Returns how many. A locked
    /// clip keeps its automation: only the other side of its transition is
    /// written, and a transition locked on both sides is skipped.
    @discardableResult
    mutating func autoCrossfade(_ ids: Set<UUID>?, style: TransitionStyle = .crossfade, grids: GridLookup) throws -> Int {
        let chosen = transitions(grids).filter { transition in
            guard let ids else { return true }
            return ids.contains(transition.outgoing) || ids.contains(transition.incoming)
        }
        guard !chosen.isEmpty else {
            throw EditError(ids == nil
                ? "No clips overlap on different lanes, so there is nothing to cross-fade."
                : "The selected clip does not overlap a clip on another lane.")
        }
        let open = chosen.filter { editable($0.outgoing) != nil || editable($0.incoming) != nil }
        guard !open.isEmpty else {
            throw EditError(chosen.count == 1 ? "Both clips of the transition are locked."
                                              : "Every clip of these transitions is locked.")
        }
        for transition in open {
            apply(style.moves, clip: transition.outgoing, from: transition.start, to: transition.end, incoming: false)
            apply(style.moves, clip: transition.incoming, from: transition.start, to: transition.end, incoming: true)
            // The stems: what a stem style wrote there before is taken away,
            // and a stem style writes its own.
            if let old = stemStyle(over: transition) {
                writeStemMoves(old, outgoing: transition.outgoing, incoming: transition.incoming,
                               from: transition.start, to: transition.end, on: false)
            }
            if style.usesStems {
                writeStemMoves(style, outgoing: transition.outgoing, incoming: transition.incoming,
                               from: transition.start, to: transition.end, on: true)
            }
            setMark(over: transition, style: style)
        }
        return open.count
    }

    /// One side of a transition on one clip, every kind. `start` and `end`
    /// are timeline beats.
    mutating func apply(_ moves: TransitionMoves, clip id: UUID, from start: Double, to end: Double,
                                incoming: Bool) {
        guard let i = editable(id) else { return }
        let anchor = Double(clips[i].anchorBeat)
        let (localStart, localEnd) = (start - anchor, end - anchor)
        // The clip's level when fully in: what it was drawn at on the far
        // side of the fade - unless that was silence, in which case the
        // resting level, since fading to or from silence would be no fade.
        let reference = AutomationCurve(kind: .volume, automation: clips[i].automation)
            .value(at: incoming ? localEnd : localStart)
        let full = reference <= Automation.silenceDB + 0.5 ? Automation.defaultVolumeDB : reference
        let recipe = moves.recipe(incoming: incoming)
        for kind in AutomationKind.allCases {
            write(kind, into: &clips[i].automation, from: localStart, to: localEnd, full: full, value: recipe[kind])
        }
    }

    /// Replaces a clip's points of `kind` over `start…end` (clip-local) with
    /// `value`, or - with no value - clears them, keeping the curve on either
    /// side.
    private func write(_ kind: AutomationKind, into automation: inout ClipAutomation, from start: Double,
                       to end: Double, full: Double, value: ((Double) -> Double)?) {
        let existing = automation.nodes(kind)
        guard value != nil || !existing.isEmpty else { return }
        let before = AutomationCurve(kind: kind, automation: automation)
        let margin = Self.crossfadeGuard
        var nodes = existing.filter { $0.beat < start - margin || $0.beat > end + margin }
        nodes.append(AutomationNode(beat: start - margin, value: before.value(at: start - margin)))
        nodes.append(AutomationNode(beat: end + margin, value: before.value(at: end + margin)))
        if let value {
            func stored(_ t: Double) -> Double {
                let raw = value(t)
                if kind == .volume {
                    return raw < 0.001 ? Automation.silenceDB : max(Automation.silenceDB, full + 20 * log10(raw))
                }
                return min(max(raw, kind.range.lowerBound), kind.range.upperBound)
            }
            let times = Self.crossfadeTimes(length: end - start, value)
            for (n, t) in times.enumerated() {
                // Few points, so each segment is bent to pass through the
                // shape's own value half way along it: an equal-power fade
                // stays level through the middle without a point every beat.
                var tension = 0.0
                if n + 1 < times.count {
                    let (a, b) = (stored(t), stored(times[n + 1]))
                    let share = (stored((t + times[n + 1]) / 2) - a) / (b - a)
                    if abs(b - a) > 1e-6, share > 0.02, share < 0.98 {
                        tension = min(max(log2(log(share) / log(0.5)) / 2, -1), 1)
                    }
                }
                nodes.append(AutomationNode(beat: start + t * (end - start), value: stored(t), tension: tension))
            }
        }
        automation.setNodes(kind, nodes)
    }
}
