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
    ///
    /// - Parameter maxBeats: the longest a transition is written, 0 for the
    ///   whole overlap. A record dropped far back over another then mixes
    ///   over the last `maxBeats` of the overlap only, and is held silent
    ///   until that begins - two records at full level for a minute is not
    ///   a mix.
    mutating func remix(_ ids: Set<UUID>, from before: MixDocument, style: TransitionStyle,
                        maxBeats: Int = 0, grids: GridLookup) {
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
                if let stems = bar.mark.style, stems.usesStems {
                    clearStemMoves(stems, clip: id, from: start, to: end)
                }
                // A shortened transition held the incoming record silent from
                // where it begins to where its bar does: that goes too.
                if id == old.incoming, bar.start > old.start + 1e-6 {
                    let margin = Self.crossfadeGuard + 1e-9
                    let (low, high) = (old.start + shift - anchor - margin, start - anchor + margin)
                    let volume = clips[now].automation.volume.filter { $0.beat < low || $0.beat > high }
                    clips[now].automation.setNodes(.volume, volume)
                }
                clips[now].automation.transitions.removeAll {
                    anchor + $0.end > start + 1e-6 && anchor + $0.start < end - 1e-6
                }
            }
        }

        // And is written over the overlaps there are now.
        for overlap in transitions(grids) where involved(overlap) {
            guard editable(overlap.outgoing) != nil || editable(overlap.incoming) != nil else { continue }
            let choice = kept[Pair(outgoing: overlap.outgoing, incoming: overlap.incoming)] ?? .preset(style)
            // Over the whole overlap, or its last `maxBeats`.
            let start = maxBeats > 0 ? max(overlap.start, overlap.end - Double(maxBeats)) : overlap.start
            let transition = Transition(outgoing: overlap.outgoing, incoming: overlap.incoming,
                                        outgoingLane: overlap.outgoingLane, incomingLane: overlap.incomingLane,
                                        start: start, end: overlap.end)
            apply(choice.moves, clip: transition.outgoing, from: transition.start, to: transition.end, incoming: false)
            apply(choice.moves, clip: transition.incoming, from: transition.start, to: transition.end, incoming: true)
            if case .preset(let preset) = choice, preset.usesStems {
                writeStemMoves(preset, outgoing: transition.outgoing, incoming: transition.incoming,
                               from: transition.start, to: transition.end, on: true)
            }
            // Shortened: the incoming record waits, silent, until it begins.
            if start > overlap.start + 1e-6, let i = editable(overlap.incoming) {
                let anchor = Double(clips[i].anchorBeat)
                let margin = Self.crossfadeGuard + 1e-9
                let (low, high) = (overlap.start - anchor - margin, start - anchor - 1e-9)
                let volume = clips[i].automation.volume.filter { $0.beat < low || $0.beat > high }
                clips[i].automation.setNodes(.volume, [
                    AutomationNode(beat: overlap.start - anchor, value: Automation.silenceDB),
                ] + volume)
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

    /// The longest an automatic transition runs, in beats; 0 is the whole
    /// overlap - from where the record was dropped, as MixMeister did.
    static let lengths = [0, 8, 16, 32, 64]
    static let lengthKey = "autoMixBeats"
    static let styleKey = "autoMixStyle"

    /// The transition a dropped track gets: its own choice, apart from the
    /// style picked for a selected part, so mixing one part by hand never
    /// changes what the next drop does. Air Fade - a fade with the bass
    /// thinned by a high-pass - until another is chosen.
    static var style: TransitionStyle {
        get { UserDefaults.standard.string(forKey: styleKey).flatMap(TransitionStyle.init) ?? .air }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: styleKey) }
    }

    static var maxBeats: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: lengthKey)
            return lengths.contains(stored) ? stored : 0
        }
        set { UserDefaults.standard.set(newValue, forKey: lengthKey) }
    }

    static func lengthTitle(_ beats: Int) -> String {
        beats == 0 ? "Whole Overlap" : "Last \(beats) Beats"
    }
}
