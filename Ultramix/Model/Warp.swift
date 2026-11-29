//
//  Warp.swift
//  Ultramix
//
//  Warp markers: a grid that follows a record whose tempo is not one tempo.
//
//  One tempo per track is right for a record made on a machine. A drummer
//  speeds up, two takes are cut together, a transfer from tape runs a little
//  slow at the end - and the lines sit on the kicks for a minute and beside
//  them after (GridFit says where). A warp marker pins one beat line to the
//  place in the file where that beat really falls. Between two markers the
//  grid runs straight at the tempo they make; before the first marker it
//  starts at bar one, as always; after the last it goes on at the track's
//  own tempo.
//
//  Nothing is rendered for it. A clip of a warped track is played as a run
//  of pieces, each a stretch of the file at one tempo (`pieces(of:)`), which
//  is what the renderer plays anyway: a looping clip is such a run already.
//  A marker sits on a whole beat, where the stretcher restarts its grains in
//  any case, so a piece begins where a grain would have begun.
//
//  With no markers every formula here is the one that was there before, to
//  the bit: a track that is not warped plays, draws and saves as it did.
//

import Foundation

/// One beat line pinned to the file: beat `beat`, counted from bar one,
/// falls `seconds` into the file.
nonisolated struct WarpMarker: Codable, Sendable, Equatable {
    var beat: Int
    var seconds: Double

    /// A piece may run between half and twice the track's tempo - what the
    /// stretcher is held to. A marker that asks for more is a mistake.
    static let ratioRange = 0.5...2.0

    /// The markers that can be used, in order: after bar one, each later in
    /// beats and in seconds than the one before, inside the file, and
    /// making a tempo within `ratioRange` of the track's. The others are
    /// dropped, so a hand-edited library cannot make a grid run backwards.
    static func valid(_ markers: [WarpMarker], bpm: Double, firstBeatSeconds: Double,
                      durationSeconds: Double) -> [WarpMarker] {
        guard bpm.isFinite, bpm > 0 else { return [] }
        var result: [WarpMarker] = []
        var last = WarpMarker(beat: 0, seconds: firstBeatSeconds)
        for marker in markers.sorted(by: { $0.beat < $1.beat }) {
            guard marker.seconds.isFinite, marker.beat > last.beat, marker.seconds > last.seconds,
                  marker.seconds < durationSeconds else { continue }
            let local = Double(marker.beat - last.beat) * 60 / (marker.seconds - last.seconds)
            guard ratioRange.contains(local / bpm) else { continue }
            result.append(marker)
            last = marker
        }
        return result
    }
}

nonisolated extension WarpMarker {
    /// The markers with line `beat` pinned to `seconds`, in place of a
    /// marker already on that line. Bar one is not pinned: it is where the
    /// grid starts, and is moved as it always was.
    static func pinning(_ markers: [WarpMarker], beat: Int, seconds: Double) -> [WarpMarker] {
        guard beat > 0, seconds.isFinite else { return markers }
        return (markers.filter { $0.beat != beat } + [WarpMarker(beat: beat, seconds: seconds)])
            .sorted { $0.beat < $1.beat }
    }

    /// The kick nearest a place in the file, if one lies within `reach`.
    static func nearestKick(_ kicks: [Double], to seconds: Double, within reach: Double) -> Double? {
        kicks.min { abs($0 - seconds) < abs($1 - seconds) }.flatMap { abs($0 - seconds) <= reach ? $0 : nil }
    }
}

/// A warped grid worked out: the anchors, and the tempo of the stretch that
/// starts at each. Built once for a clip, then asked many times.
nonisolated struct WarpMap: Sendable, Equatable {
    /// Bar one, then the markers.
    let beats: [Double]
    let seconds: [Double]
    /// The tempo from each anchor to the next; after the last, the track's.
    let bpms: [Double]

    init(grid: SourceGrid) {
        let markers = WarpMarker.valid(grid.warp, bpm: grid.bpm, firstBeatSeconds: grid.firstBeatSeconds,
                                       durationSeconds: grid.durationSeconds)
        var beats = [0.0], seconds = [grid.firstBeatSeconds], bpms: [Double] = []
        for marker in markers {
            bpms.append((Double(marker.beat) - beats[beats.count - 1]) * 60 / (marker.seconds - seconds[seconds.count - 1]))
            beats.append(Double(marker.beat))
            seconds.append(marker.seconds)
        }
        bpms.append(max(grid.bpm, 1e-6))
        self.beats = beats
        self.seconds = seconds
        self.bpms = bpms
    }

    /// The stretch a beat lies in. Before bar one counts as the first: the
    /// pre-roll runs at the tempo the record starts with.
    private func piece(ofBeat beat: Double) -> Int {
        var index = 0
        while index + 1 < beats.count, beat >= beats[index + 1] { index += 1 }
        return index
    }

    private func piece(ofSeconds time: Double) -> Int {
        var index = 0
        while index + 1 < seconds.count, time >= seconds[index + 1] { index += 1 }
        return index
    }

    /// Where in the file a beat falls; beats count from bar one.
    func seconds(atBeat beat: Double) -> Double {
        let i = piece(ofBeat: beat)
        return seconds[i] + (beat - beats[i]) * 60 / bpms[i]
    }

    /// The beat, from bar one, that a place in the file is.
    func beat(atSeconds time: Double) -> Double {
        let i = piece(ofSeconds: time)
        return beats[i] + (time - seconds[i]) * bpms[i] / 60
    }
}

/// A stretch of the timeline that plays a stretch of one file at one tempo:
/// a `ClipSegment`, or the part of one between two warp markers.
nonisolated struct SourcePiece: Sendable, Equatable {
    let start: Double
    let end: Double
    /// Timeline beat at which the file's first sample would play, were the
    /// whole file at this piece's tempo.
    let fileStart: Double
    let bpm: Double

    /// The frame of the file that plays at a timeline beat inside the piece.
    func frame(atBeat beat: Double, sampleRate: Double) -> Double {
        (beat - fileStart) * 60 / bpm * sampleRate
    }
}

nonisolated extension SourceGrid {
    var isWarped: Bool { !warp.isEmpty }

    var warpMap: WarpMap { WarpMap(grid: self) }

    /// Where in the file beat `beat` falls, counted from bar one.
    func seconds(atBeat beat: Double) -> Double {
        isWarped ? warpMap.seconds(atBeat: beat) : firstBeatSeconds + beat * 60 / max(bpm, 1)
    }

    /// The beat, from bar one, at a place in the file.
    func beat(atSeconds seconds: Double) -> Double {
        isWarped ? warpMap.beat(atSeconds: seconds) : (seconds - firstBeatSeconds) * bpm / 60
    }

    /// Where in the file a beat counted from the file's first sample falls -
    /// a clip's geometry counts from there (`ClipGeometry.fileStart`).
    func seconds(atFileBeat beat: Double) -> Double {
        isWarped ? warpMap.seconds(atBeat: beat - preRollBeats) : beat * 60 / max(bpm, 1)
    }

    /// The time of gridline `k`, for the beatgrid editor.
    func time(ofLine k: Int) -> Double {
        isWarped ? warpMap.seconds(atBeat: Double(k)) : BeatLines.time(ofLine: k, bpm: bpm, firstBeat: firstBeatSeconds)
    }

    /// The gridline nearest a place in the file.
    func nearestLine(to seconds: Double) -> Int {
        isWarped ? Int(warpMap.beat(atSeconds: seconds).rounded())
                 : BeatLines.nearestLine(to: seconds, bpm: bpm, firstBeat: firstBeatSeconds)
    }

    /// The gridlines inside a window of the song - `BeatLines.indices`, on
    /// the bent grid when there is one. Nil when the window is empty, lies
    /// outside the song, or holds more than `limit` lines.
    func lineIndices(from: Double, to: Double, limit: Int = 20_000) -> ClosedRange<Int>? {
        guard isWarped else {
            return BeatLines.indices(from: from, to: to, bpm: bpm, firstBeat: firstBeatSeconds,
                                     duration: durationSeconds, limit: limit)
        }
        let end = min(max(to, 0), max(durationSeconds, 0))
        let start = min(max(from, 0), end)
        guard end > start else { return nil }
        let map = warpMap
        let (low, high) = (map.beat(atSeconds: start), map.beat(atSeconds: end))
        guard low.isFinite, high.isFinite, abs(low) < 1e9, abs(high) < 1e9 else { return nil }
        let first = Int(low.rounded(.up)), last = Int(high.rounded(.down))
        guard last >= first, last - first <= limit else { return nil }
        return first...last
    }

    /// The kicks as a straight grid at the track's tempo would see them:
    /// each moved by as much as the bent grid has moved its beat. What
    /// `GridFit` is given for a warped track, so its bar shows how well the
    /// markers hold instead of how far the record drifts.
    func straightened(_ kicks: [Double]) -> [Double] {
        guard isWarped else { return kicks }
        let map = warpMap
        return kicks.map { firstBeatSeconds + map.beat(atSeconds: $0) * 60 / max(bpm, 1) }
    }

    /// A segment of a clip of this track as the pieces it plays: itself,
    /// or - warped - cut wherever a marker changes the tempo.
    func pieces(of segment: ClipSegment) -> [SourcePiece] {
        guard isWarped else {
            return [SourcePiece(start: segment.start, end: segment.end, fileStart: segment.fileStart, bpm: bpm)]
        }
        let map = warpMap
        // The timeline beat this copy's bar one sits on.
        let downbeat = segment.fileStart + preRollBeats
        var result: [SourcePiece] = []
        for i in map.beats.indices {
            let from = i == 0 ? segment.start : max(segment.start, downbeat + map.beats[i])
            let to = i + 1 < map.beats.count ? min(segment.end, downbeat + map.beats[i + 1]) : segment.end
            guard to - from > 1e-9 else { continue }
            result.append(SourcePiece(start: from, end: to,
                                      fileStart: downbeat + map.beats[i] - map.seconds[i] * map.bpms[i] / 60,
                                      bpm: map.bpms[i]))
        }
        return result
    }
}

// MARK: - Following the kicks

/// Warp markers worked out from the kicks the analyser hears. The grid is
/// walked along the record eight beats at a time. In each stretch the tempo
/// nearest the one before that puts most kicks on the lines is found, and a
/// straight line through those kicks says where the stretch's first beat
/// falls and how long its beats are; that first beat is pinned. Each stretch
/// starts from where the one before ended, so a drift is followed as far as
/// it goes, not just for the half beat an offset can be read within. Where
/// no steady kick is heard - a breakdown, a fill - nothing is pinned, and
/// the grid runs on at the tempo it had.
nonisolated enum AutoWarp {
    static let windowBeats = 8
    /// Fewer kicks than this share of a window's beats: not judged.
    static let minimumKickShare = 0.375
    /// At least this share of a window's kicks in one cluster: steady.
    static let steadyAbove = 0.5
    /// How far a window's tempo may lie from the one before, either way,
    /// and the steps it is looked for in.
    static let tempoReach = 0.03
    static let tempoStep = 0.001
    /// A marker that moves its line by less than this is left out: under
    /// what a kick's own position is known to.
    static let worthMoving = 0.003
    /// A record whose kicks never leave the lines by more than this needs
    /// no markers at all.
    static let fitsWithin = 0.008

    static func markers(kicks: [Double], bpm: Double, firstBeatSeconds: Double,
                        durationSeconds: Double) -> [WarpMarker] {
        guard bpm.isFinite, bpm > 0, durationSeconds > 0, !kicks.isEmpty else { return [] }
        let sorted = kicks.sorted()
        let nominal = 60 / bpm
        let length = Double(windowBeats)
        // The grid as bent so far: the last pinned line, and the beat
        // length it runs on with.
        var anchorBeat = 0.0, anchorSeconds = firstBeatSeconds, beat = nominal

        var found: [WarpMarker] = []
        // Where the last steady window ended, should the next not be one.
        var closing: WarpMarker?
        var worst = 0.0
        var window = 0
        var index = 0
        let steps = Int((tempoReach / tempoStep).rounded())
        while anchorSeconds + (Double(window) + length - anchorBeat) * beat < durationSeconds {
            let start = anchorSeconds + (Double(window) - anchorBeat) * beat
            while index < sorted.count, sorted[index] < start - beat { index += 1 }

            // The kicks of the window read against a beat length: which
            // line each is nearest, and how far from it.
            func read(_ candidate: Double) -> (lines: [Double], times: [Double], offsets: [Double]) {
                var lines: [Double] = [], times: [Double] = [], offsets: [Double] = []
                var i = index
                while i < sorted.count, sorted[i] < start + (length - 0.5) * candidate {
                    if sorted[i] >= start - candidate / 2 {
                        let position = (sorted[i] - start) / candidate
                        lines.append(position.rounded())
                        times.append(sorted[i])
                        offsets.append((position - position.rounded()) * candidate)
                    }
                    i += 1
                }
                return (lines, times, offsets)
            }

            // Nearest the tempo before first, so of two that fit alike the
            // one that changes least is taken.
            var best: (beat: Double, centre: Double, members: Int)?
            for step in 0...(2 * steps) {
                let offset = Double((step + 1) / 2) * tempoStep * (step % 2 == 0 ? -1 : 1)
                let candidate = beat * (1 + offset)
                let cluster = GridFit.densestCluster(read(candidate).offsets, beat: candidate)
                if cluster.members > (best?.members ?? 0) { best = (candidate, cluster.centre, cluster.members) }
            }
            var steady = false
            if let best {
                let kicks = read(best.beat)
                if Double(kicks.offsets.count) >= minimumKickShare * length, best.members >= 3,
                   Double(best.members) >= steadyAbove * Double(kicks.offsets.count) {
                    // A straight line through the kicks of the cluster: its
                    // slope is the beat length, its start the first beat.
                    let members = kicks.offsets.indices.filter { abs(kicks.offsets[$0] - best.centre) <= GridFit.clusterRadius }
                    let count = Double(members.count)
                    let meanLine = members.reduce(0.0) { $0 + kicks.lines[$1] } / max(count, 1)
                    let meanTime = members.reduce(0.0) { $0 + kicks.times[$1] } / max(count, 1)
                    let spread = members.reduce(0.0) { $0 + (kicks.lines[$1] - meanLine) * (kicks.lines[$1] - meanLine) }
                    let slope = spread > 1e-9
                        ? members.reduce(0.0) { $0 + (kicks.lines[$1] - meanLine) * (kicks.times[$1] - meanTime) } / spread
                        : best.beat
                    if !members.isEmpty, slope > nominal / 2, slope < nominal * 2 {
                        let pinned = meanTime - meanLine * slope
                        worst = max(worst, abs(pinned - (firstBeatSeconds + Double(window) * nominal)),
                                    abs(pinned + length * slope - (firstBeatSeconds + (Double(window) + length) * nominal)))
                        if window > 0 {
                            found.append(WarpMarker(beat: window, seconds: pinned))
                            anchorBeat = Double(window)
                            anchorSeconds = pinned
                        }
                        beat = slope
                        closing = WarpMarker(beat: window + windowBeats, seconds: anchorSeconds + (Double(window) + length - anchorBeat) * slope)
                        steady = true
                    }
                }
            }
            if !steady, let end = closing {
                found.append(end)
                closing = nil
            }
            window += windowBeats
        }
        if let end = closing { found.append(end) }
        guard worst > fitsWithin else { return [] }
        // A window's own start and the end of the one before can both be
        // there: the later one on a beat is the one measured.
        var unique: [WarpMarker] = []
        for marker in found.sorted(by: { $0.beat < $1.beat }) {
            if unique.last?.beat == marker.beat { unique[unique.count - 1] = marker } else { unique.append(marker) }
        }
        return WarpMarker.valid(thinned(unique, firstBeatSeconds: firstBeatSeconds), bpm: bpm,
                                firstBeatSeconds: firstBeatSeconds, durationSeconds: durationSeconds)
    }

    /// The markers less those the grid would pass within `worthMoving` of
    /// anyway, running straight between their neighbours - the least needed
    /// first, until every one left is needed.
    static func thinned(_ markers: [WarpMarker], firstBeatSeconds: Double) -> [WarpMarker] {
        var kept = markers
        while kept.count > 1 {
            var least: (index: Int, error: Double)?
            // The last marker has no neighbour after it and stays: it is
            // where the grid is handed back to the track's own tempo.
            for i in 0..<(kept.count - 1) {
                let before = i == 0 ? WarpMarker(beat: 0, seconds: firstBeatSeconds) : kept[i - 1]
                let after = kept[i + 1]
                let share = Double(kept[i].beat - before.beat) / Double(after.beat - before.beat)
                let straight = before.seconds + share * (after.seconds - before.seconds)
                let error = abs(kept[i].seconds - straight)
                if error < (least?.error ?? .infinity) { least = (i, error) }
            }
            guard let least, least.error < worthMoving else { break }
            kept.remove(at: least.index)
        }
        return kept
    }
}
