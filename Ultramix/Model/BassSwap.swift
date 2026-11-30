//
//  BassSwap.swift
//  Ultramix
//
//  The transitions that move stems as well as the two records' volume.
//
//  Bass Swap: both records play over each other at full level, and in the
//  middle of the overlap one bassline is exchanged for the other. Two
//  basslines at once are what makes a long blend muddy; drums and vocals
//  can share the room, the low end cannot.
//
//  Vocal Handoff: the next record comes in without its vocals, and they
//  only come in once the outgoing record is gone - so two singers never
//  sing over each other.
//
//  Stem Blend: both of those at once, the long blend of a club set.
//
//  Each is a transition style like the others (Crossfade.swift) with one
//  thing more: it writes the volume of the stems it moves - silent stretches
//  that end or begin as a step on a whole beat. Ordinary points in the stem
//  rows, to be moved by hand like any other. Only those stems' points inside
//  the overlap are touched, and they are taken away again when the bar gets
//  another style, moves, or is deleted.
//

import Foundation

nonisolated extension TransitionStyle {
    /// The basslines change over in the middle of the overlap.
    var swapsBass: Bool { self == .bassSwap || self == .stemBlend }
    /// The next record's vocals wait until the outgoing record is gone.
    var holdsVocals: Bool { self == .vocalHandoff || self == .stemBlend }
    /// The stems the outgoing song keeps over the transition, the others
    /// silent; nil for a style that does not thin it.
    var outgoingKeeps: Set<Stem>? {
        switch self {
        case .vocalsOut: [.vocals]
        case .vocalsDrumsOut: [.vocals, .drums]
        default: nil
        }
    }

    /// Whether the style writes stem automation - and so needs its songs
    /// separated.
    var usesStems: Bool { swapsBass || holdsVocals || outgoingKeeps != nil }

    /// The stems whose volume the style writes.
    var movedStems: [Stem] {
        if let keeps = outgoingKeeps { return Stem.allCases.filter { !keeps.contains($0) } }
        return (swapsBass ? [.bass] : []) + (holdsVocals ? [.vocals] : [])
    }
}

nonisolated extension MixDocument {
    /// The beat a bass swap over `start…end` changes basslines on: the
    /// middle, on a whole beat where one lies inside.
    static func bassSwapBeat(from start: Double, to end: Double) -> Double {
        let middle = ((start + end) / 2).rounded()
        return middle > start + 1e-6 && middle < end - 1e-6 ? middle : (start + end) / 2
    }

    /// Takes away what `style` wrote on one clip's stems over `start…end`
    /// (timeline beats): the volume points of the stems it moves, inside
    /// that stretch. A locked clip keeps them.
    mutating func clearStemMoves(_ style: TransitionStyle, clip id: UUID, from start: Double, to end: Double) {
        guard let i = editable(id) else { return }
        let anchor = Double(clips[i].anchorBeat)
        let margin = Self.crossfadeGuard + 1e-9
        let (low, high) = (start - anchor - margin, end - anchor + margin)
        for stem in style.movedStems {
            let kept = clips[i].parts[stem].automation.volume.filter { $0.beat < low || $0.beat > high }
            clips[i].parts[stem].automation.setNodes(.volume, kept)
        }
    }

    /// Writes the stems' side of `style` over `start…end` (timeline beats),
    /// or with `on` false takes it away. A locked clip keeps its automation,
    /// as it does in every transition.
    mutating func writeStemMoves(_ style: TransitionStyle, outgoing: UUID, incoming: UUID,
                                 from start: Double, to end: Double, on: Bool) {
        for id in [outgoing, incoming] { clearStemMoves(style, clip: id, from: start, to: end) }
        guard on else { return }
        let rest = AutomationKind.volume.restValue
        let silent = Automation.silenceDB
        let margin = Self.crossfadeGuard + 1e-9
        if style.swapsBass {
            let swap = Self.bassSwapBeat(from: start, to: end)
            if let i = editable(incoming) {
                let anchor = Double(clips[i].anchorBeat)
                let nodes = clips[i].parts[.bass].automation.volume + [
                    AutomationNode(beat: start - anchor, value: silent),
                    AutomationNode(beat: swap - anchor, value: silent),
                    AutomationNode(beat: swap - anchor, value: rest),
                ]
                clips[i].parts[.bass].automation.setNodes(.volume, nodes)
            }
            if let i = editable(outgoing) {
                let anchor = Double(clips[i].anchorBeat)
                let existing = clips[i].parts[.bass].automation.volume
                // From wherever the stem's own curve has it before the
                // overlap, unless that is silence already.
                let before = existing.last { $0.beat < start - anchor - margin }?.value ?? rest
                clips[i].parts[.bass].automation.setNodes(.volume, existing + [
                    AutomationNode(beat: swap - anchor, value: before <= silent ? rest : before),
                    AutomationNode(beat: swap - anchor, value: silent),
                ])
            }
        }
        if let keeps = style.outgoingKeeps, let i = editable(outgoing) {
            // The outgoing song thinned to what it keeps from the start of
            // the transition; its end is the hard cut.
            let anchor = Double(clips[i].anchorBeat)
            for stem in Stem.allCases where !keeps.contains(stem) {
                let existing = clips[i].parts[stem].automation.volume
                let before = existing.last { $0.beat < start - anchor - margin }?.value ?? rest
                clips[i].parts[stem].automation.setNodes(.volume, existing + [
                    AutomationNode(beat: start - anchor, value: before <= silent ? rest : before),
                    AutomationNode(beat: start - anchor, value: silent),
                    AutomationNode(beat: end - anchor, value: silent),
                ])
            }
        }
        if style.holdsVocals, let i = editable(incoming) {
            // Silent across the whole overlap, in at full where it ends.
            let anchor = Double(clips[i].anchorBeat)
            let nodes = clips[i].parts[.vocals].automation.volume + [
                AutomationNode(beat: start - anchor, value: silent),
                AutomationNode(beat: end - anchor, value: silent),
                AutomationNode(beat: end - anchor, value: rest),
            ]
            clips[i].parts[.vocals].automation.setNodes(.volume, nodes)
        }
    }

    /// Kept for the bass swap's own callers and checks.
    mutating func writeBassSwap(outgoing: UUID, incoming: UUID, from start: Double, to end: Double, on: Bool) {
        writeStemMoves(.bassSwap, outgoing: outgoing, incoming: incoming, from: start, to: end, on: on)
    }

    /// The stem-moving style of the bar over a transition, if its bar has
    /// one - on either clip, since the bar belongs to whichever was not
    /// locked.
    func stemStyle(over transition: Transition) -> TransitionStyle? {
        for id in [transition.outgoing, transition.incoming] {
            guard let i = index(of: id) else { continue }
            let anchor = Double(clips[i].anchorBeat)
            if let style = clips[i].automation.transitions.first(where: {
                ($0.style?.usesStems ?? false) && anchor + $0.end > transition.start + 1e-6
                    && anchor + $0.start < transition.end - 1e-6
            })?.style {
                return style
            }
        }
        return nil
    }

    /// Whether a bar that swaps basslines lies over a transition.
    func hasBassSwap(over transition: Transition) -> Bool {
        stemStyle(over: transition)?.swapsBass ?? false
    }
}
