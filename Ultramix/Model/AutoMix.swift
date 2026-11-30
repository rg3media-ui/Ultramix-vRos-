//
//  AutoMix.swift
//  Ultramix
//
//  Auto Mix: wherever a record is put over the end of another, the
//  transition is written there at once, and it follows the record when the
//  record is moved.
//
//  A transition belongs to an overlap (Crossfade.swift): a clip on one lane
//  comes in while a clip on another still plays, and the transition covers
//  exactly that stretch - from where the incoming record was put to where
//  the outgoing one ends. So dropping the next record is the whole gesture:
//  where it lands is where the mix begins.
//
//  Moving a record afterwards moves the overlap, and the points written
//  over the old one would stay behind on the record that did not move - a
//  fade to silence in the middle of it. `remix` is the repair, made once at
//  the end of a move: the transitions the moved clips had are taken away,
//  from where each clip now carries them, and written again over the
//  overlaps there are now. A bar keeps the style it was given; an overlap
//  that is new gets the style asked for.
//
//  Only what a transition wrote is taken away: the points inside its bar.
//  An overlap that never had a bar had nothing written over it, and
//  whatever is drawn there by hand is left alone.
//

import Foundation

nonisolated extension MixDocument {
    /// The bar over a transition, on whichever of its two clips holds it,
    /// with its range in timeline beats.
    func mark(over transition: Transition) -> (mark: TransitionMark, start: Double, end: Double)? {
        for id in [transition.incoming, transition.outgoing] {
            guard let i = index(of: id) else { continue }
            let anchor = Double(clips[i].anchorBeat)
            if let mark = clips[i].automation.transitions.first(where: {
                anchor + $0.end > transition.start + 1e-6 && anchor + $0.start < transition.end - 1e-6
            }) {
                return (mark, anchor + mark.start, anchor + mark.end)
            }
        }
        return nil
    }

    /// Writes the transitions of the clips in `ids` again after they were
    /// added, moved or trimmed: `before` is the mix as it was. See the top
    /// of this file. Locked clips keep their automation, as in every
    /// transition; a transition between two clips that are not in `ids` is
    /// not touched.
    mutating func remix(_ ids: Set<UUID>, from before: MixDocument, style: TransitionStyle, grids: GridLookup) {
        func involved(_ transition: Transition) -> Bool {
            ids.contains(transition.outgoing) || ids.contains(transition.incoming)
        }
        struct Pair: Hashable {
            let outgoing: UUID
            let incoming: UUID
        }
        var kept: [Pair: TransitionChoice] = [:]

        // What was written before goes, from where each clip carries it now.
        for old in before.transitions(grids) where involved(old) {
            guard let bar = before.mark(over: old) else { continue }
            if let choice = bar.mark.choice { kept[Pair(outgoing: old.outgoing, incoming: old.incoming)] = choice }
            for id in [old.outgoing, old.incoming] {
                guard let was = before.index(of: id), let now = editable(id) else { continue }
                let shift = Double(clips[now].anchorBeat - before.clips[was].anchorBeat)
                let (start, end) = (bar.start + shift, bar.end + shift)
                clearAutomation(clip: id, from: start, to: end)
                let anchor = Double(clips[now].anchorBeat)
                if bar.mark.style == .bassSwap {
                    let margin = Self.crossfadeGuard + 1e-9
                    let bass = clips[now].parts[.bass].automation.volume.filter {
                        $0.beat < start - anchor - margin || $0.beat > end - anchor + margin
                    }
                    clips[now].parts[.bass].automation.setNodes(.volume, bass)
                }
                clips[now].automation.transitions.removeAll {
                    anchor + $0.end > start + 1e-6 && anchor + $0.start < end - 1e-6
                }
            }
        }

        // And is written over the overlaps there are now.
        for transition in transitions(grids) where involved(transition) {
            guard editable(transition.outgoing) != nil || editable(transition.incoming) != nil else { continue }
            let choice = kept[Pair(outgoing: transition.outgoing, incoming: transition.incoming)] ?? .preset(style)
            apply(choice.moves, clip: transition.outgoing, from: transition.start, to: transition.end, incoming: false)
            apply(choice.moves, clip: transition.incoming, from: transition.start, to: transition.end, incoming: true)
            if choice == .preset(.bassSwap) {
                writeBassSwap(outgoing: transition.outgoing, incoming: transition.incoming,
                              from: transition.start, to: transition.end, on: true)
            }
            switch choice {
            case .preset(let preset):
                setMark(over: transition, style: preset)
            case .custom(let moves):
                // The bar as `setMark` puts it, then its own moves on it.
                setMark(over: transition, style: nil)
                if let owner = editable(transition.incoming) ?? editable(transition.outgoing),
                   let last = clips[owner].automation.transitions.indices.last {
                    clips[owner].automation.transitions[last].custom = moves
                }
            }
        }
    }
}

/// Whether transitions are written by themselves (see above): on, until it
/// is switched off - which is how a mix is laid out fastest.
nonisolated enum AutoMix {
    static let storageKey = "autoMix"

    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: storageKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: storageKey) }
    }
}
