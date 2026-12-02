//
//  SmartMix.swift
//  Ultramix
//
//  Auto Mix that plans: twenty songs dropped at once should come out as a
//  mix worth listening to before anything is touched, and be easy to put
//  right where it is not.
//
//  A plain Auto Mix writes one style at one length over every overlap. That
//  is the right thing for a record put somewhere by hand - where it was put
//  is the decision - and the wrong thing for a row of songs nobody has
//  placed yet. For those each pair is planned on its own:
//
//   - How long. As long as the incoming song's intro and the outgoing
//     song's outro both allow (MixStructure.swift): 8, 16, 32 or 64 beats,
//     so neither song's full part is mixed over.
//
//   - Where. The mix ends where the outgoing song's outro stops being loud
//     enough to mix against - the tail of a fade is trimmed off - and the
//     incoming song starts on its bar one. Whatever lies before bar one is
//     not on the grid (the analyser puts bar one on the first bar it hears
//     and goes on hearing): a spoken intro, a free-time opening. A pickup
//     of a bar is left on; more than that is trimmed away, up to sixteen
//     bars - beyond which bar one is more likely misread than the song a
//     minute of preamble, and the song is left whole.
//
//   - Which style. The style chosen for Auto Mix, unless the pair argues
//     against a long blend: tempos more than 8 % apart get a quick one,
//     keys that do not sit together a short one that takes the outgoing
//     song's bass out.
//
//   - What tempo. The outgoing song keeps its own until the mix begins;
//     the mix moves to the incoming song's and arrives as it ends
//     (`setMixTempo`).
//
//  And the order: `arranged` sorts a drop into a climb through the tempos,
//  taking of the songs near in tempo the one whose key sits with the last.
//
//  Putting a song somewhere else in the order afterwards is `reorder`: the
//  songs after it close up, the ones after its new place make room, and
//  only the mixes that have new neighbours are written again - every other
//  mix moves with its two songs, untouched.
//

import Foundation

/// How the model reaches a track's key without depending on the library.
typealias KeyLookup = (UUID) -> MusicalKey?

nonisolated enum SmartMix {
    /// Tempos further apart than this, as a share, are not blended: both
    /// songs would be heard stretched. A turntable's fader reaches 6 to 8 %.
    static let tempoJump = 0.08
    /// The quick mix for a tempo jump, and its length in beats.
    static let jumpStyle = TransitionStyle.tape
    static let jumpBeats = 8
    /// The mix for two keys that do not sit together, and its longest.
    static let clashStyle = TransitionStyle.air
    static let clashBeats = 16

    /// More before bar one than a pickup: trimmed off an incoming song -
    static let pickupBeats = 4.0
    /// - unless it is more than this, where the song is left whole.
    static let longestPreamble = 64.0

    enum Reason: Equatable, Sendable {
        /// Nothing against the chosen style.
        case chosen
        case tempoJump
        case keyClash

        var note: String {
            switch self {
            case .chosen: ""
            case .tempoJump: "tempos far apart"
            case .keyClash: "keys clash"
            }
        }
    }

    struct Plan: Equatable, Sendable {
        var style: TransitionStyle
        var beats: Int
        var reason: Reason
    }

    /// The mix for a pair: `house` is the style chosen for Auto Mix,
    /// `intro` and `outro` the incoming song's intro and the outgoing
    /// song's outro in beats (0: none).
    static func plan(house: TransitionStyle, outBPM: Double, inBPM: Double, outKey: MusicalKey?, inKey: MusicalKey?,
                     intro: Int, outro: Int) -> Plan {
        let room = BeatmixLength.smart(intro: intro, outro: outro).beats
        if outBPM > 0, inBPM > 0, abs(inBPM / outBPM - 1) > tempoJump {
            return Plan(style: jumpStyle, beats: jumpBeats, reason: .tempoJump)
        }
        if let outKey, let inKey, !MixMatch.keysFit(outKey, inKey) {
            return Plan(style: clashStyle, beats: min(room, clashBeats), reason: .keyClash)
        }
        return Plan(style: house, beats: room, reason: .chosen)
    }

    struct Entry: Equatable, Sendable {
        var id: UUID
        var bpm: Double
        var key: MusicalKey?
    }

    /// How much slower than the song before a song may be and still come
    /// next: the order climbs, but 124 after 125 is not a step down anyone
    /// hears.
    static let stepDown = 0.03

    /// A drop put in order: a climb through the tempos, and among the songs
    /// near in tempo the one whose key sits with the song before. It starts
    /// from `reference` - what the mix ends on - or, with none, from the
    /// slowest song. Songs of one tempo and key keep the order they came in.
    static func arranged(_ entries: [Entry], after reference: MixMatch.Reference? = nil) -> [UUID] {
        var left = entries
        var order: [UUID] = []
        var last = reference
        while !left.isEmpty {
            let pick: Int
            if let last, last.bpm > 0 {
                func cost(_ entry: Entry) -> Double {
                    let step = entry.bpm / last.bpm - 1
                    // Down is dearer than up: the set climbs.
                    let tempo = step >= 0 ? step / stepDown : -step / stepDown * 3 + 1
                    let key = last.key.flatMap { a in entry.key.map { MixMatch.keysFit(a, $0) ? 0.0 : 1.0 } } ?? 0.5
                    return tempo + key
                }
                pick = left.indices.min { cost(left[$0]) < cost(left[$1]) }!
            } else {
                pick = left.indices.min { left[$0].bpm < left[$1].bpm }!
            }
            let entry = left.remove(at: pick)
            order.append(entry.id)
            last = MixMatch.Reference(bpm: entry.bpm, key: entry.key)
        }
        return order
    }

    // MARK: - Settings

    /// Whether a drop of several songs is planned pair by pair (see the top
    /// of this file). On until switched off.
    static let planKey = "smartMix"
    static var plans: Bool {
        get { UserDefaults.standard.object(forKey: planKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: planKey) }
    }

    /// Whether a mix changes tempo inside itself (`setMixTempo`). On until
    /// switched off.
    static let tempoKey = "tempoInMix"
    static var tempoInMix: Bool {
        get { UserDefaults.standard.object(forKey: tempoKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: tempoKey) }
    }

    /// Whether a drop of several songs is put in order by tempo and key.
    /// On until switched off.
    static let arrangeKey = "arrangeDrop"
    static var arranges: Bool {
        get { UserDefaults.standard.object(forKey: arrangeKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: arrangeKey) }
    }
}

nonisolated extension MixDocument {
    /// The clip the mix ends on, by where its music ends; of two ending
    /// together, the one added later.
    func lastSounding(_ grids: GridLookup) -> (index: Int, shape: ClipGeometry, end: Double)? {
        clips.enumerated().compactMap { index, clip -> (index: Int, shape: ClipGeometry, end: Double)? in
            guard let grid = grids(clip.trackID) else { return nil }
            let shape = ClipGeometry(clip: clip, grid: grid)
            return (index, shape, Self.soundEnd(clip, shape, grid))
        }
        .max { $0.end < $1.end || ($0.end == $1.end && $0.index < $1.index) }
    }

    /// A track added after the end of the mix with a planned mix into it
    /// (see the top of this file). Returns the new clip and its plan; the
    /// plan is nil for the first track of a mix, which has nothing to mix
    /// out of, and where there was no room for a planned mix and the track
    /// went in as a plain beatmix instead.
    @discardableResult
    mutating func addClipPlanned(trackID: UUID, grid: SourceGrid, house: TransitionStyle,
                                 structures: StructureLookup, keys: KeyLookup, tempoInMix: Bool = true,
                                 grids: GridLookup) throws -> (id: UUID, plan: SmartMix.Plan?) {
        func lookup(_ id: UUID) -> SourceGrid? { id == trackID ? grid : grids(id) }
        guard let last = lastSounding(lookup), let outGrid = lookup(clips[last.index].trackID) else {
            return (try addClip(trackID: trackID, grid: grid, grids: grids), nil)
        }
        let outgoing = clips[last.index]
        let outStructure = structures(outgoing.trackID)

        // Where the outgoing song stops being worth mixing against, and how
        // long its outro is up to there - its own, only while the clip
        // still ends where the song does.
        var outro = 0
        var mixEnd = (last.end / Double(Clip.beatsPerBar) + 1e-9).rounded(.down) * Double(Clip.beatsPerBar)
        if !outgoing.looping, outgoing.trimEnd == 0, let structure = outStructure,
           let outroStart = structure.outroStartBeat, let outroEnd = structure.outroEndBeat,
           Double(outgoing.anchorBeat + outroEnd) <= last.end + 1e-6,
           Double(outgoing.anchorBeat + outroStart) > last.shape.start {
            outro = structure.outroBeats
            mixEnd = Double(outgoing.anchorBeat + outroEnd)
        }
        let plan = SmartMix.plan(house: house, outBPM: outgoing.targetBPM ?? outGrid.bpm, inBPM: grid.bpm,
                                 outKey: keys(outgoing.trackID), inKey: keys(trackID),
                                 intro: structures(trackID)?.introBeats ?? 0, outro: outro)

        var attempt = self
        // The tail after the mix's end - a fade nobody would hear under the
        // next song, or the file's silence - is trimmed off, so the clip
        // ends where its mix does.
        if !outgoing.locked, !outgoing.looping, mixEnd < last.shape.end - 1e-6, mixEnd > last.shape.start + 1 {
            try? attempt.trimClip(outgoing.id, edge: .end, to: mixEnd, grids: lookup)
        }
        guard let out = attempt.index(of: outgoing.id).flatMap({ attempt.geometry(attempt.clips[$0], lookup) }) else {
            return (try addClip(trackID: trackID, grid: grid, grids: grids), nil)
        }

        var clip = Clip(trackID: trackID, lane: 0, anchorBeat: 0)
        // What comes before bar one is not on the grid: off it goes, unless
        // it is only a pickup - or so long that bar one is the doubt.
        if grid.preRollBeats > SmartMix.pickupBeats, grid.preRollBeats <= SmartMix.longestPreamble {
            clip.trimStart = grid.preRollBeats
        }
        let probe = ClipGeometry(clip: clip, grid: grid)
        let bar = Double(Clip.beatsPerBar)
        let target = out.end - Double(plan.beats)
        // Its left edge on or after the start of the mix, bar one on a bar.
        clip.anchorBeat = Int(((target - probe.start - 1e-6) / bar).rounded(.up) * bar)
        clip.tempoAnchorBeat = clip.anchorBeat
        let shape = ClipGeometry(clip: clip, grid: grid)
        let lanes = Self.lanesAfter(outgoing.lane, count: laneCount).dropLast()
        guard target > out.start + 1e-6, shape.start >= -1e-9, shape.end > out.end + 1e-6,
              let lane = lanes.first(where: { candidate in
                  clip.lane = candidate
                  return attempt.fits(clip, lookup)
              }) else {
            // No room for the plan: the plain beatmix, as before.
            let length = BeatmixLength(rawValue: plan.beats) ?? .beats16
            if let id = try? addClip(trackID: trackID, grid: grid, beatmix: length, grids: grids) { return (id, nil) }
            return (try addClip(trackID: trackID, grid: grid, beatmix: .noTransition, grids: grids), nil)
        }
        clip.lane = lane
        attempt.clips.append(clip)
        guard let overlap = attempt.transitions(lookup).first(where: { $0.outgoing == outgoing.id && $0.incoming == clip.id })
        else {
            return (try addClip(trackID: trackID, grid: grid, beatmix: .noTransition, grids: grids), nil)
        }
        attempt.writeMix(.preset(plan.style), over: overlap, tempo: tempoInMix)
        self = attempt
        return (clip.id, plan)
    }

    // MARK: - The order

    /// The songs of the mix in the order they play: by where each starts.
    /// A clip that lies wholly inside another on a different lane - a loop
    /// or a voice laid over a song - is not one of them: it belongs to the
    /// song it lies over (`riders`).
    func songOrder(_ grids: GridLookup) -> [UUID] {
        let shapes = clips.compactMap { clip in geometry(clip, grids).map { (clip, $0) } }
        return shapes.filter { clip, shape in
            !shapes.contains { other, span in
                other.id != clip.id && other.lane != clip.lane
                    && span.start <= shape.start + 1e-6 && span.end >= shape.end - 1e-6
                    && span.length > shape.length + 1e-6
            }
        }
        .sorted { $0.1.start < $1.1.start || ($0.1.start == $1.1.start && $0.1.end < $1.1.end) }
        .map { $0.0.id }
    }

    /// Moves the song `id` to another place in the order: before the song
    /// that now stands at `index` of `songOrder`, or to the end. The songs
    /// that followed it close up, the ones after its new place make room,
    /// and only the mixes whose two songs are new to each other are written
    /// again - in `style`, `beats` long (the outgoing song's last so many;
    /// a plan's length where `structures` are given). Every other mix moves
    /// with its songs as it is, and so does whatever is laid over a song.
    ///
    /// Throws, and changes nothing, when a song involved is locked or the
    /// new order has no room on the lanes.
    mutating func reorder(_ id: UUID, toIndex index: Int, style: TransitionStyle, beats: Int = 32,
                          structures: StructureLookup? = nil, keys: KeyLookup? = nil,
                          tempoInMix: Bool = true, grids: GridLookup) throws {
        let order = songOrder(grids)
        guard let from = order.firstIndex(of: id) else { throw EditError("That track is not one of the mix's songs.") }
        var next = order
        next.remove(at: from)
        let to = min(max(index > from ? index - 1 : index, 0), next.count)
        guard to != from else { return }
        next.insert(id, at: to)
        try rebuild(order: next, was: order, style: style, beats: beats, structures: structures, keys: keys,
                    tempoInMix: tempoInMix, grids: grids)
    }

    /// The songs put in the order `next`, as `reorder` describes.
    mutating func rebuild(order next: [UUID], was order: [UUID], style: TransitionStyle, beats: Int,
                          structures: StructureLookup?, keys: KeyLookup?, tempoInMix: Bool,
                          grids: GridLookup) throws {
        guard Set(next) == Set(order), next.count == order.count else { return }
        guard let first = zip(next, order).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset else { return }
        let before = self
        func shape(_ id: UUID, in document: MixDocument) -> ClipGeometry? {
            document.index(of: id).flatMap { document.geometry(document.clips[$0], grids) }
        }
        // What is laid over each song goes where its song goes.
        let songs = Set(order)
        var riders: [UUID: [UUID]] = [:]
        for clip in clips where !songs.contains(clip.id) {
            guard let span = shape(clip.id, in: before) else { continue }
            let host = order.last { shape($0, in: before).map { $0.start <= span.start + 1e-6 && $0.end >= span.end - 1e-6 } ?? false }
            if let host { riders[host, default: []].append(clip.id) }
        }
        let moving = Array(next[first...])
        let carried = Set(moving).union(moving.flatMap { riders[$0] ?? [] })
        if clips.contains(where: { carried.contains($0.id) && $0.locked }) {
            throw EditError("A locked clip is among the songs that would move.")
        }
        let wasAfter = Dictionary(uniqueKeysWithValues: zip(order.dropFirst(), order))   // song: the one before it
        let bar = Double(Clip.beatsPerBar)
        // The style each newly met pair gets, by its incoming song.
        var planned: [UUID: TransitionStyle] = [:]

        for position in first..<next.count {
            let id = next[position]
            guard let i = index(of: id), let old = shape(id, in: before) else { continue }
            var start = old.start
            var lane = clips[i].lane
            if position == 0 {
                // First in the mix: where the mix began.
                start = order.first.flatMap { shape($0, in: before)?.start } ?? 0
            } else {
                let previous = next[position - 1]
                guard let p = index(of: previous), let was = shape(previous, in: before),
                      let now = shape(previous, in: self) else { continue }
                if wasAfter[id] == previous {
                    // The same two as before: as far apart as they were.
                    start = now.start + (old.start - was.start)
                } else {
                    // New to each other: the mix as a drop would make it.
                    var length = Double(beats)
                    planned[id] = style
                    if let structures, let grid = grids(clips[i].trackID), let outGrid = grids(clips[p].trackID) {
                        let outro = clips[p].looping || clips[p].trimEnd > 0 ? 0 : structures(clips[p].trackID)?.outroBeats ?? 0
                        let plan = SmartMix.plan(house: style, outBPM: clips[p].targetBPM ?? outGrid.bpm, inBPM: grid.bpm,
                                                 outKey: keys?(clips[p].trackID), inKey: keys?(clips[i].trackID),
                                                 intro: structures(clips[i].trackID)?.introBeats ?? 0, outro: outro)
                        length = Double(plan.beats)
                        planned[id] = plan.style
                    }
                    start = now.end - min(length, max(bar, now.length - bar))
                }
                if lane == clips[p].lane {
                    lane = Self.lanesAfter(clips[p].lane, count: laneCount).first ?? lane
                }
            }
            // By whole bars, so its bar one stays on a bar line.
            let delta = Int(((start - old.start) / bar).rounded(.up) * bar)
            for mover in [id] + (riders[id] ?? []) {
                guard let m = index(of: mover) else { continue }
                clips[m].anchorBeat += delta
                clips[m].tempoAnchorBeat += delta
                clips[m].rampStartBeat = clips[m].rampStartBeat.map { $0 + delta }
            }
            clips[i].lane = lane
        }
        // Nothing before the start of the mix, and no two on one lane.
        let shapes = clips.compactMap { clip in geometry(clip, grids).map { (clip, $0) } }
        if let earliest = shapes.map(\.1.start).min(), earliest < -1e-9 {
            let lift = Int((-earliest / bar).rounded(.up) * bar)
            for i in clips.indices {
                clips[i].anchorBeat += lift
                clips[i].tempoAnchorBeat += lift
                clips[i].rampStartBeat = clips[i].rampStartBeat.map { $0 + lift }
            }
        }
        for i in clips.indices where moving.contains(clips[i].id) {
            var probe = self
            let clip = probe.clips.remove(at: i)
            if !probe.fits(clip, grids) {
                guard let free = (0..<laneCount).first(where: { lane in
                    var moved = clip
                    moved.lane = lane
                    return probe.fits(moved, grids)
                }) else {
                    self = before
                    throw EditError("There is no room on the lanes for that order - add a lane first.")
                }
                clips[i].lane = free
            }
        }

        // The mixes: one between two songs that no longer meet is taken
        // away, one between two that meet for the first time is written,
        // and a pair that kept each other keeps its mix as it is - it moved
        // with them.
        func same(_ a: Transition, _ b: Transition) -> Bool { a.outgoing == b.outgoing && a.incoming == b.incoming }
        let had = before.transitions(grids)
        let has = transitions(grids)
        for old in had where !has.contains(where: { same($0, old) }) {
            clearMix(over: old, asIn: before)
        }
        for overlap in has where !had.contains(where: { same($0, overlap) }) {
            writeMix(.preset(planned[overlap.incoming] ?? style), over: overlap, tempo: tempoInMix)
        }
    }
}
