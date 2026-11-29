//
//  BassSwap.swift
//  Ultramix
//
//  The bass swap: two records play over each other at full level, and in
//  the middle of the overlap one bassline is exchanged for the other. Two
//  basslines at once are what makes a long blend muddy; drums and vocals
//  can share the room, the low end cannot.
//
//  It is a transition style like the others (Crossfade.swift) with one
//  thing more: besides the two records' volume, it writes the bass stem's
//  volume on both - silent on the incoming record up to the middle, silent
//  on the outgoing one from there, each a step on a whole beat. Ordinary
//  points in the stem rows, to be moved by hand like any other.
//
//  Only the bass stems' points inside the overlap are touched, and they are
//  taken away again when the bar gets another style, moves, or is deleted.
//

import Foundation

nonisolated extension MixDocument {
    /// The beat a bass swap over `start…end` changes basslines on: the
    /// middle, on a whole beat where one lies inside.
    static func bassSwapBeat(from start: Double, to end: Double) -> Double {
        let middle = ((start + end) / 2).rounded()
        return middle > start + 1e-6 && middle < end - 1e-6 ? middle : (start + end) / 2
    }

    /// Writes the bass stems' side of a bass swap over `start…end`
    /// (timeline beats), or with `on` false takes it away. A locked clip
    /// keeps its automation, as it does in every transition.
    mutating func writeBassSwap(outgoing: UUID, incoming: UUID, from start: Double, to end: Double, on: Bool) {
        let margin = Self.crossfadeGuard + 1e-9
        let rest = AutomationKind.volume.restValue
        let silent = Automation.silenceDB
        let swap = Self.bassSwapBeat(from: start, to: end)
        for (id, isIncoming) in [(outgoing, false), (incoming, true)] {
            guard let i = editable(id) else { continue }
            let anchor = Double(clips[i].anchorBeat)
            let (low, high) = (start - anchor - margin, end - anchor + margin)
            var nodes = clips[i].parts[.bass].automation.volume.filter { $0.beat < low || $0.beat > high }
            if on {
                let at = swap - anchor
                if isIncoming {
                    nodes += [
                        AutomationNode(beat: start - anchor, value: silent),
                        AutomationNode(beat: at, value: silent),
                        AutomationNode(beat: at, value: rest),
                    ]
                } else {
                    // From wherever the stem's own curve has it before the
                    // overlap, unless that is silence already.
                    let before = nodes.last { $0.beat < low }?.value ?? rest
                    nodes += [
                        AutomationNode(beat: at, value: before <= silent ? rest : before),
                        AutomationNode(beat: at, value: silent),
                    ]
                }
            }
            clips[i].parts[.bass].automation.setNodes(.volume, nodes)
        }
    }

    /// Whether a bar marked as a bass swap lies over a transition - on
    /// either clip, since the bar belongs to whichever was not locked.
    func hasBassSwap(over transition: Transition) -> Bool {
        [transition.outgoing, transition.incoming].contains { id in
            guard let i = index(of: id) else { return false }
            let anchor = Double(clips[i].anchorBeat)
            return clips[i].automation.transitions.contains {
                $0.style == .bassSwap && anchor + $0.end > transition.start + 1e-6
                    && anchor + $0.start < transition.end - 1e-6
            }
        }
    }
}
