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

    /// Takes away what the bar over `old` wrote - a transition of `before`,
    /// the mix as it was - from where each of its two clips carries it now.
    /// Returns what the bar wrote; nil when there was no bar, and then
    /// nothing is touched: what is drawn there is somebody's own.
    @discardableResult
    mutating func clearMix(over old: Transition, asIn before: MixDocument) -> TransitionChoice? {
        guard let bar = before.mark(over: old) else { return nil }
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
            // The tempo the mix wrote (`setMixTempo`) goes with it: the
            // point back to where the record begins, its ramp start gone.
            // Only while both still stand where the mix put them - moved
            // by hand since, they are somebody's own.
            if id == old.incoming,
               clips[now].tempoAnchorBeat == Int(end.rounded(.down)),
               clips[now].rampStartBeat == Int(start.rounded(.up)) {
                clips[now].tempoAnchorBeat = max(clips[now].anchorBeat, Int((old.start + shift).rounded(.up)))
                clips[now].rampStartBeat = nil
            }
        }
        return bar.mark.choice
    }

    /// The tempo of a mix: the outgoing record keeps its own until the mix
    /// begins, and from there the mix moves to the incoming record's,
    /// arriving as the mix ends. So the incoming record's tempo point goes
    /// on the end of the mix and its ramp starts where the mix does.
    ///
    /// Left to the tempo map's default - a straight line from one record's
    /// point to the next - a song at 125 followed by one at 130 crept up
    /// through all of its four minutes, never once at its own tempo.
    mutating func setMixTempo(incoming id: UUID, from start: Double, to end: Double) {
        guard let i = editable(id) else { return }
        let (first, last) = (Int(start.rounded(.up)), Int(end.rounded(.down)))
        guard last > first else { return }
        clips[i].tempoAnchorBeat = last
        clips[i].rampStartBeat = first
    }

    /// Writes `choice` over an overlap and puts its bar there: over all of
    /// it, or - with `maxBeats` above 0 - over its last `maxBeats`, the
    /// incoming record held silent until that begins. Locked clips keep
    /// their automation; an overlap locked on both sides is left alone.
    ///
    /// - Parameter tempo: the mix's tempo is written too (`setMixTempo`).
    mutating func writeMix(_ choice: TransitionChoice, over overlap: Transition, maxBeats: Double = 0,
                           tempo: Bool = false) {
        guard editable(overlap.outgoing) != nil || editable(overlap.incoming) != nil else { return }
        let start = maxBeats > 0 ? max(overlap.start, overlap.end - maxBeats) : overlap.start
        let transition = Transition(outgoing: overlap.outgoing, incoming: overlap.incoming,
                                    outgoingLane: overlap.outgoingLane, incomingLane: overlap.incomingLane,
                                    start: start, end: overlap.end)
        if tempo { setMixTempo(incoming: transition.incoming, from: transition.start, to: transition.end) }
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
            // Where its own curve has it as the transition begins. A
            // fade starts from silence there and brings it up; a style
            // that leaves its volume alone (Vocals Out) writes nothing,
            // and one silent point alone would be silence to the end of
            // the record - so it steps in at its level, on that beat.
            let level = AutomationCurve(kind: .volume, automation: clips[i].automation).value(at: start - anchor)
            var held = [AutomationNode(beat: overlap.start - anchor, value: Automation.silenceDB)]
            if level > Automation.silenceDB + 0.5 {
                held.append(AutomationNode(beat: start - anchor, value: Automation.silenceDB))
                held.append(AutomationNode(beat: start - anchor, value: level))
            }
            let volume = clips[i].automation.volume.filter { $0.beat < low || $0.beat > high }
            clips[i].automation.setNodes(.volume, held + volume)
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
    ///   a mix. `AutoMix.outroLength` is the outgoing record's outro, which
    ///   needs `sections` (`mixBeats`).
    mutating func remix(_ ids: Set<UUID>, from before: MixDocument, style: TransitionStyle,
                        maxBeats: Int = 0, sections: SectionLookup? = nil, tempoInMix: Bool = false,
                        grids: GridLookup) {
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
            if let choice = clearMix(over: old, asIn: before) {
                kept[Pair(outgoing: old.outgoing, incoming: old.incoming)] = choice
            }
        }

        // And is written over the overlaps there are now.
        for overlap in transitions(grids) where involved(overlap) {
            let choice = kept[Pair(outgoing: overlap.outgoing, incoming: overlap.incoming)] ?? .preset(style)
            writeMix(choice, over: overlap,
                     maxBeats: mixBeats(maxBeats, outgoing: overlap.outgoing, sections: sections, grids: grids),
                     tempo: tempoInMix)
        }
    }

    // MARK: - How long

    /// How many beats a mix out of the clip `id` runs for a length setting:
    /// 0 is the whole overlap, a number its last so many beats, and
    /// `AutoMix.outroLength` the clip's own outro - `AutoMix.outroFallback`
    /// where its song has none read.
    func mixBeats(_ setting: Int, outgoing id: UUID, sections: SectionLookup?, grids: GridLookup) -> Double {
        guard setting == AutoMix.outroLength else { return Double(max(setting, 0)) }
        return sections.flatMap { outroBeats(of: id, sections: $0, grids: grids) } ?? Double(AutoMix.outroFallback)
    }

    /// From where a clip's song's outro begins to the clip's end, in whole
    /// beats: the stretch a mix on the sections runs over. Nil when the
    /// song's last section is not an outro, the clip loops or was trimmed
    /// back past it, or what is left is too short to mix over; never more
    /// than `AutoMix.longestOutro`.
    func outroBeats(of id: UUID, sections: SectionLookup, grids: GridLookup) -> Double? {
        guard let i = index(of: id), !clips[i].looping, let grid = grids(clips[i].trackID) else { return nil }
        let list = sections(clips[i].trackID)
        guard list.count > 1, list[list.count - 1].kind == .outro else { return nil }
        let shape = ClipGeometry(clip: clips[i], grid: grid)
        let pieces = shape.segments().flatMap { grid.pieces(of: $0) }
        let duration = min(grid.soundEndSeconds ?? grid.durationSeconds, grid.durationSeconds)
        guard let outro = SectionRules.placed(list, duration: duration, pieces: pieces)
            .last(where: { $0.index == list.count - 1 }) else { return nil }
        let beats = (shape.end - outro.start).rounded()
        guard beats >= Double(AutoMix.shortestOutro) else { return nil }
        return min(beats, Double(AutoMix.longestOutro))
    }

    // MARK: - A drop snaps to the mix

    /// Where a record of `length` beats dropped with its left edge at
    /// `startBeat` on `lane` should start instead, so that it comes in
    /// exactly where its mix begins: the length setting's beats before the
    /// end of the record it was dropped over. Dropped earlier it would wait
    /// there in silence and come in part-way through itself.
    ///
    /// Nil when there is nothing to snap to: no record on another lane
    /// plays there and ends first, the setting is the whole overlap, the
    /// drop already lies inside the mix, or the record is too short to
    /// outlast the one it lands on from there.
    func mixStart(dropAt startBeat: Double, lane: Int, length: Double, setting: Int,
                  sections: SectionLookup?, grids: GridLookup) -> Double? {
        let under = clips.compactMap { clip -> (id: UUID, end: Double)? in
            guard clip.lane != lane, let shape = geometry(clip, grids),
                  shape.start < startBeat - 1e-6, startBeat < shape.end - 1e-6,
                  startBeat + length > shape.end + 1e-6 else { return nil }
            return (clip.id, shape.end)
        }
        // Of two it lies over, the one that ends last is the one it mixes with.
        guard let outgoing = under.max(by: { $0.end < $1.end }) else { return nil }
        let beats = mixBeats(setting, outgoing: outgoing.id, sections: sections, grids: grids)
        guard beats > 0, length > beats + 1e-6 else { return nil }
        let target = outgoing.end - beats
        return startBeat < target - 1e-6 ? target : nil
    }

    /// Places a track where it was dropped (`addClip`), or - where
    /// `mixStart` has a place for it - on the first bar line that puts its
    /// left edge on or after the start of its mix: nothing of its intro is
    /// lost to a wait, and the mix is at most a bar shorter than asked for.
    /// If there is no room there it goes where it was dropped after all.
    @discardableResult
    mutating func addClipAtMix(trackID: UUID, grid: SourceGrid, lane: Int, startBeat: Double, setting: Int,
                               sections: SectionLookup?, grids: GridLookup) throws -> UUID {
        func lookup(_ id: UUID) -> SourceGrid? { id == trackID ? grid : grids(id) }
        let probe = Clip(trackID: trackID, lane: lane, anchorBeat: 0)
        let shape = ClipGeometry(clip: probe, grid: grid)
        if let target = mixStart(dropAt: startBeat, lane: lane, length: shape.end - shape.start, setting: setting,
                                 sections: sections, grids: lookup) {
            let bar = Double(Clip.beatsPerBar)
            // Left edge = anchor + shape.start, the probe standing on 0.
            let anchor = ((target - shape.start - 1e-6) / bar).rounded(.up) * bar
            if let id = try? addClip(trackID: trackID, grid: grid, lane: lane, startBeat: anchor + shape.start, grids: grids) {
                return id
            }
        }
        return try addClip(trackID: trackID, grid: grid, lane: lane, startBeat: startBeat, grids: grids)
    }

    // MARK: - Mixing an ending by hand

    /// One click: the mix out of the clips in `ids` written at their
    /// endings - over the last beats of each overlap they go out into (the
    /// length setting, as a drop's), in place of the bar that was there. If
    /// none of them goes out into another record, the overlaps they come in
    /// on; if there is none of those either, each clip's own ending is
    /// faded, with nothing to mix into.
    ///
    /// Returns how many transitions or endings were written.
    @discardableResult
    mutating func mixEndings(of ids: Set<UUID>, choice: TransitionChoice, setting: Int,
                             sections: SectionLookup?, tempoInMix: Bool = false, grids: GridLookup) throws -> Int {
        let all = transitions(grids)
        var chosen = all.filter { ids.contains($0.outgoing) }
        if chosen.isEmpty { chosen = all.filter { ids.contains($0.incoming) } }
        if !chosen.isEmpty {
            let open = chosen.filter { editable($0.outgoing) != nil || editable($0.incoming) != nil }
            guard !open.isEmpty else {
                throw EditError(chosen.count == 1 ? "Both clips of the transition are locked."
                                                  : "Every clip of these transitions is locked.")
            }
            let before = self
            for overlap in open {
                clearMix(over: overlap, asIn: before)
                writeMix(choice, over: overlap,
                         maxBeats: mixBeats(setting, outgoing: overlap.outgoing, sections: sections, grids: grids),
                         tempo: tempoInMix)
            }
            return open.count
        }
        let own = clips.filter { ids.contains($0.id) }
        guard !own.isEmpty else { throw EditError("Select a track to mix its ending.") }
        guard own.contains(where: { !$0.locked }) else {
            throw EditError(own.count == 1 ? "The clip is locked." : "The clips are locked.")
        }
        guard !choice.moves.recipe(incoming: false).isEmpty else {
            throw EditError("\(choice.title) needs a next track to mix into - put one over this track's ending first.")
        }
        var written = 0
        for clip in own where !clip.locked {
            guard let shape = geometry(clip, grids) else { continue }
            let length = mixBeats(setting, outgoing: clip.id, sections: sections, grids: grids)
            let beats = length > 0 ? length : Double(AutoMix.outroFallback)
            apply(choice.moves, clip: clip.id, from: max(shape.start, shape.end - beats), to: shape.end, incoming: false)
            written += 1
        }
        return written
    }

    /// A transition for stretches marked by hand, written at the ending
    /// instead of exactly where they were marked: the stretch says which
    /// clip, `setting` how long (`mixBeats`).
    ///
    /// Where the marked clips overlap, the mix goes over the end of that
    /// overlap, as a drop's does. Where they do not, an outgoing clip gets
    /// its side over its last beats and an incoming one over its first.
    @discardableResult
    mutating func applyTransitionAtEnds(_ choice: TransitionChoice, over ranges: [ClipRange], setting: Int,
                                        sections: SectionLookup?, tempoInMix: Bool = false,
                                        grids: GridLookup) throws -> Int {
        let held = ranges.compactMap { heldRange($0, grids: grids) }
        guard !held.isEmpty else { throw EditError("Mark a stretch of at least a beat on a clip first.") }
        func shape(_ id: UUID) -> ClipGeometry? { index(of: id).flatMap { geometry(clips[$0], grids) } }
        func beats(_ id: UUID) -> Double {
            let length = mixBeats(setting, outgoing: id, sections: sections, grids: grids)
            return length > 0 ? length : Double(AutoMix.outroFallback)
        }
        func ending(_ id: UUID) -> ClipRange? {
            shape(id).map { ClipRange(clip: id, start: max($0.start, $0.end - beats(id)), end: $0.end) }
        }
        func opening(_ id: UUID, like other: UUID) -> ClipRange? {
            shape(id).map { ClipRange(clip: id, start: $0.start, end: min($0.end, $0.start + beats(other))) }
        }
        let all = transitions(grids)
        var overlap: Transition?
        if held.count >= 2 {
            let sorted = held.sorted { (shape($0.clip)?.start ?? $0.start) < (shape($1.clip)?.start ?? $1.start) }
            let (out, into) = (sorted[0].clip, sorted[1].clip)
            overlap = all.first { $0.outgoing == out && $0.incoming == into }
            if overlap == nil {
                guard let a = ending(out), let b = opening(into, like: out) else { return 0 }
                return try applyTransition(choice, over: [a, b], grids: grids)
            }
        } else {
            let range = held[0]
            overlap = transition(over: range.start, range.end, grids: grids)
                .flatMap { $0.outgoing == range.clip || $0.incoming == range.clip ? $0 : nil }
                ?? all.first { $0.outgoing == range.clip }
            if overlap == nil {
                guard let shape = shape(range.clip) else { return 0 }
                let incoming = range.start - shape.start < shape.end - range.end
                guard let stretch = incoming ? opening(range.clip, like: range.clip) : ending(range.clip) else { return 0 }
                return try applyTransition(choice, over: [stretch], grids: grids)
            }
        }
        guard let overlap else { return 0 }
        guard editable(overlap.outgoing) != nil || editable(overlap.incoming) != nil else {
            throw EditError("Both clips of the transition are locked.")
        }
        let before = self
        clearMix(over: overlap, asIn: before)
        writeMix(choice, over: overlap,
                 maxBeats: mixBeats(setting, outgoing: overlap.outgoing, sections: sections, grids: grids),
                 tempo: tempoInMix)
        return 2
    }

    // MARK: - The next record, brought in at a place

    /// Brings the record that follows the clip `outgoing` in at `beat` - a
    /// section line of the outgoing song, say: it is moved so that it
    /// starts there, everything after it moves with it and keeps its own
    /// mixes, and the mix between the two is written from there to the
    /// outgoing clip's end, in the style its bar had or else `style`.
    ///
    /// "The record that follows" is the first to start after `outgoing`
    /// does, on another lane, that plays on past its end. A record's bar
    /// one lands on the bar line nearest `beat`, with whatever comes before
    /// bar one ahead of it; one whose head was trimmed starts there.
    ///
    /// Returns the record brought in.
    @discardableResult
    mutating func bringNext(into outgoing: UUID, atBeat beat: Double, style: TransitionStyle,
                            tempoInMix: Bool = false, grids: GridLookup) throws -> UUID {
        guard let o = index(of: outgoing), let out = geometry(clips[o], grids) else {
            throw EditError("That track is gone.")
        }
        guard beat > out.start + 1e-6, beat < out.end - Self.minimumMarkBeats + 1e-6 else {
            throw EditError("Pick a place inside the track, before its end.")
        }
        let lane = clips[o].lane
        let after = clips.compactMap { clip -> (clip: Clip, shape: ClipGeometry)? in
            guard clip.id != outgoing, clip.lane != lane, let shape = geometry(clip, grids),
                  shape.start > out.start + 1e-6, shape.end > out.end + 1e-6 else { return nil }
            return (clip, shape)
        }
        guard let next = after.min(by: { $0.shape.start < $1.shape.start }) else {
            throw EditError("There is no track after this one on another lane to bring in. Drop the next track first.")
        }
        guard !next.clip.locked else { throw EditError("The next track is locked.") }
        // How far its left edge stands from its anchor: behind it for an
        // intro before bar one, ahead of it for a trimmed head.
        let offset = next.shape.start - Double(next.clip.anchorBeat)
        let bar = Double(Clip.beatsPerBar)
        let anchor = Int(((offset <= 0 ? beat : beat - offset) / bar).rounded() * bar)
        let delta = anchor - next.clip.anchorBeat

        let before = self
        if delta != 0 {
            // It and everything that starts after it: the rest of the mix
            // follows, each record as far from the one before as it was.
            let followers = Set(clips.compactMap { clip -> UUID? in
                guard clip.id != outgoing, let shape = geometry(clip, grids),
                      shape.start >= next.shape.start - 1e-6 else { return nil }
                return clip.id
            })
            try nudgeClips(followers, byBeats: delta, grids: grids)
        }
        guard let overlap = transitions(grids).first(where: { $0.outgoing == outgoing && $0.incoming == next.clip.id }) else {
            self = before
            throw EditError("The next track would not overlap this one from there.")
        }
        let kept = before.transitions(grids)
            .first { $0.outgoing == outgoing && $0.incoming == next.clip.id }
            .flatMap { clearMix(over: $0, asIn: before) }
        writeMix(kept ?? .preset(style), over: overlap, tempo: tempoInMix)
        return next.clip.id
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
    /// overlap - from where the record was dropped, as MixMeister did - and
    /// `outroLength` the outgoing record's outro, from its sections.
    static let lengths = [0, 8, 16, 32, 64, outroLength]
    /// In place of a number of beats: from where the outgoing record's
    /// outro begins (SongSections.swift) to its end.
    static let outroLength = -1
    /// What an outro mix runs where the song has no outro read.
    static let outroFallback = 32
    /// An outro shorter than this is no stretch to mix over, and one longer
    /// than `longestOutro` is more likely a misread ending than an outro.
    static let shortestOutro = 8
    static let longestOutro = 128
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

    /// Soft Ending: the styles that end in a hard cut (Vocals Out, Vocals +
    /// Drums Out) fade what is left of the outgoing song over the last
    /// eighth of the transition instead. Off until switched on.
    static let softEndingKey = "softEnding"
    static var softEnding: Bool {
        get { UserDefaults.standard.bool(forKey: softEndingKey) }
        set { UserDefaults.standard.set(newValue, forKey: softEndingKey) }
    }

    static var maxBeats: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: lengthKey)
            return lengths.contains(stored) ? stored : 0
        }
        set { UserDefaults.standard.set(newValue, forKey: lengthKey) }
    }

    static func lengthTitle(_ beats: Int) -> String {
        switch beats {
        case 0: "Whole Overlap"
        case outroLength: "The Outro (from the Sections)"
        default: "Last \(beats) Beats"
        }
    }

    /// The length beside the style on the Auto Mix button.
    static func lengthShort(_ beats: Int) -> String {
        switch beats {
        case 0: ""
        case outroLength: "Outro"
        default: "\(beats)"
        }
    }
}
