//
//  PointEdit.swift
//  Ultramix
//
//  Automation points copied and pasted, set to a value typed in, and a
//  stem mix or a filter sweep written over a marked stretch of a clip.
//
//  Copy takes the selected points of one row - one kind, the clip's own row
//  or one stem's - with their distances from the first of them. Paste puts
//  them down from a beat on another clip, or the same one, in the same kind
//  of row: a filter sweep made once goes on every record, on the drums of
//  each. What was in that row over the pasted stretch is replaced, as a
//  paste over a region replaces it in a DAW.
//

import Foundation

/// Points copied out of one row.
nonisolated struct PointClipboard: Sendable, Equatable {
    var kind: AutomationKind
    /// The stem row they came from; nil for a clip's own.
    var part: Stem?
    /// The lane they came from: where Paste looks for a clip when none is
    /// selected.
    var lane: Int
    /// Beats from the first point, which is at 0.
    var nodes: [AutomationNode]

    var length: Double { nodes.map(\.beat).max() ?? 0 }
}

nonisolated extension MixDocument {
    /// The selected points as a clipboard; nil when none are selected.
    func copiedPoints(_ selection: AutomationSelection) -> PointClipboard? {
        var timeline: [AutomationNode] = []
        var lane = 0
        for (id, nodes) in selection.nodes where !nodes.isEmpty {
            guard let i = index(of: id) else { continue }
            lane = clips[i].lane
            let anchor = Double(clips[i].anchorBeat)
            timeline += nodes.map { AutomationNode(beat: $0.beat + anchor, value: $0.value, tension: $0.tension) }
        }
        guard let first = timeline.map(\.beat).min() else { return nil }
        let nodes = timeline.map { AutomationNode(beat: $0.beat - first, value: $0.value, tension: $0.tension) }
            .sorted { $0.beat < $1.beat }
        return PointClipboard(kind: selection.kind, part: selection.part, lane: lane, nodes: nodes)
    }

    /// Puts copied points on a clip from timeline `beat` on, in the row they
    /// came from, replacing that row's points of the kind over the stretch
    /// they cover. Points that would fall outside the clip are left out.
    /// Returns them as a selection, so they can be moved straight away.
    @discardableResult
    mutating func pastePoints(_ board: PointClipboard, into id: UUID, atBeat beat: Double,
                              grids: GridLookup) throws -> AutomationSelection {
        guard let i = index(of: id), let shape = geometry(clips[i], grids) else {
            throw EditError("There is no clip to paste the points on.")
        }
        guard !clips[i].locked else {
            throw EditError("The clip is locked, so its automation cannot be changed. Unlock it first.")
        }
        let anchor = Double(clips[i].anchorBeat)
        let span = (shape.start - anchor)...(shape.end - anchor)
        let from = beat - anchor
        let placed = board.nodes.map { AutomationNode(beat: from + $0.beat, value: $0.value, tension: $0.tension) }
            .filter { span.contains($0.beat) }
        guard !placed.isEmpty else {
            throw EditError("None of the copied points lands on the clip there - put the playhead over it.")
        }
        let (low, high) = (from - 1e-9, from + board.length + 1e-9)
        let kept = automation(i, board.part).nodes(board.kind).filter { $0.beat < low || $0.beat > high }
        if let part = board.part {
            clips[i].parts[part].automation.setNodes(board.kind, kept + placed)
        } else {
            clips[i].automation.setNodes(board.kind, kept + placed)
        }
        return AutomationSelection(kind: board.kind, part: board.part, nodes: [id: placed])
    }

    /// Sets every selected point to `value`, in the kind's own units, held
    /// to its range; they keep their beats and bends. Returns the selection
    /// as it now stands. Locked clips keep theirs.
    @discardableResult
    mutating func setPointValues(_ selection: AutomationSelection, to value: Double) -> AutomationSelection {
        let kind = selection.kind
        let level = min(max(value, kind.range.lowerBound), kind.range.upperBound)
        var result = selection
        for (id, picked) in selection.nodes {
            guard let i = editable(id) else { continue }
            var stored = automation(i, selection.part).nodes(kind)
            var updated: [AutomationNode] = []
            for node in picked {
                guard let n = stored.firstIndex(of: node) else { continue }
                stored[n].value = level
                updated.append(stored[n])
            }
            if let part = selection.part {
                clips[i].parts[part].automation.setNodes(kind, stored)
            } else {
                clips[i].automation.setNodes(kind, stored)
            }
            result.nodes[id] = updated
        }
        return result
    }
}

// MARK: - A stretch's automation

/// Everything drawn over a stretch of a clip - each kind, on the clip's own
/// row and on each stem's - to be put over a stretch of another clip, so
/// the two match.
nonisolated struct AutomationClipboard: Sendable, Equatable {
    struct Row: Sendable, Equatable {
        var part: Stem?
        var kind: AutomationKind
        /// Beats from the stretch's start; the first is at 0 and the last
        /// at `length`, with the curve's values there.
        var nodes: [AutomationNode]
    }
    var length: Double
    /// The lane it came from: where Paste looks for a clip when none is
    /// marked or selected.
    var lane: Int
    var rows: [Row]
}

nonisolated extension MixDocument {
    /// The automation over a marked stretch, row by row, kind by kind: the
    /// curve's points inside it, and its values at either end, so pasted
    /// elsewhere it plays exactly the same. Rows with nothing drawn are left
    /// out - pasting them would draw what was not there.
    func copiedAutomation(_ range: ClipRange, grids: GridLookup) throws -> AutomationClipboard {
        guard let held = heldRange(range, grids: grids), let i = index(of: held.clip) else {
            throw EditError("Select at least a beat inside the clip.")
        }
        let anchor = Double(clips[i].anchorBeat)
        let (low, high) = (held.start - anchor, held.end - anchor)
        var rows: [AutomationClipboard.Row] = []
        for part in [nil] + Stem.allCases.map(Optional.some) {
            let drawn = automation(i, part)
            for kind in AutomationKind.allCases {
                guard !drawn.nodes(kind).isEmpty || drawn.gestures.contains(where: { $0.kind == kind }) else { continue }
                let curve = AutomationCurve(kind: kind, automation: drawn)
                let inside = curve.points.filter { $0.beat > low + 1e-9 && $0.beat < high - 1e-9 }
                let nodes = [AutomationNode(beat: 0, value: curve.value(at: low))]
                    + inside.map { AutomationNode(beat: $0.beat - low, value: $0.value, tension: $0.tension) }
                    + [AutomationNode(beat: high - low, value: curve.value(at: high))]
                rows.append(AutomationClipboard.Row(part: part, kind: kind, nodes: nodes))
            }
        }
        guard !rows.isEmpty else { throw EditError("Nothing is drawn on that stretch to copy.") }
        return AutomationClipboard(length: high - low, lane: clips[i].lane, rows: rows)
    }

    /// Puts copied automation on a clip from timeline `beat` on, row by row
    /// and kind by kind, in place of what was there over that stretch; the
    /// curves on either side stay as they were. What would fall outside the
    /// clip is left out.
    mutating func pasteAutomation(_ board: AutomationClipboard, into id: UUID, atBeat beat: Double,
                                  grids: GridLookup) throws {
        guard let i = index(of: id), let shape = geometry(clips[i], grids) else {
            throw EditError("There is no clip to paste the automation on.")
        }
        guard !clips[i].locked else {
            throw EditError("The clip is locked, so its automation cannot be changed. Unlock it first.")
        }
        let anchor = Double(clips[i].anchorBeat)
        let span = (shape.start - anchor)...(shape.end - anchor)
        let (low, high) = (beat - anchor, beat - anchor + board.length)
        guard low < span.upperBound, high > span.lowerBound else {
            throw EditError("The stretch lies outside the clip - put the playhead over it.")
        }
        let margin = Self.crossfadeGuard
        for row in board.rows {
            let drawn = automation(i, row.part)
            let curve = AutomationCurve(kind: row.kind, automation: drawn)
            let kept = drawn.nodes(row.kind).filter { $0.beat < low - margin - 1e-9 || $0.beat > high + margin + 1e-9 }
            let pasted = row.nodes.map { AutomationNode(beat: low + $0.beat, value: $0.value, tension: $0.tension) }
                .filter { span.contains($0.beat) }
            // Guards just outside, so the curve before and after is as it was.
            let nodes = kept + [AutomationNode(beat: low - margin, value: curve.value(at: low - margin))] + pasted
                + [AutomationNode(beat: high + margin, value: curve.value(at: high + margin))]
            if let part = row.part {
                clips[i].parts[part].automation.setNodes(row.kind, nodes)
            } else {
                clips[i].automation.setNodes(row.kind, nodes)
            }
        }
    }

    /// Takes away everything drawn over a marked stretch, every row and
    /// kind, the curves either side kept.
    mutating func clearAutomation(_ range: ClipRange, grids: GridLookup) throws {
        guard let held = heldRange(range, grids: grids), let i = index(of: held.clip) else {
            throw EditError("Select at least a beat inside the clip.")
        }
        guard !clips[i].locked else {
            throw EditError("The clip is locked, so its automation cannot be changed. Unlock it first.")
        }
        let anchor = Double(clips[i].anchorBeat)
        let (low, high) = (held.start - anchor, held.end - anchor)
        for part in [nil] + Stem.allCases.map(Optional.some) {
            let drawn = automation(i, part)
            for kind in AutomationKind.allCases where !drawn.nodes(kind).isEmpty {
                let curve = AutomationCurve(kind: kind, automation: drawn)
                let kept = drawn.nodes(kind).filter { $0.beat < low - 1e-9 || $0.beat > high + 1e-9 }
                // The level either side, flat across the gap - to the end of
                // the stretch, then whatever came after.
                let nodes = kept + [AutomationNode(beat: low, value: curve.value(at: low)),
                                    AutomationNode(beat: high, value: curve.value(at: low)),
                                    AutomationNode(beat: high, value: curve.value(at: high))]
                if let part {
                    clips[i].parts[part].automation.setNodes(kind, nodes)
                } else {
                    clips[i].automation.setNodes(kind, nodes)
                }
            }
        }
    }
}

nonisolated extension ClipClipboard {
    /// The audio alone: the same stretch with nothing drawn on it, its
    /// stems' levels and mutes kept.
    var audioOnly: ClipClipboard {
        var board = self
        board.clip.automation = ClipAutomation()
        for stem in Stem.allCases { board.clip.parts[stem].automation = ClipAutomation() }
        return board
    }
}

// MARK: - A value typed in

nonisolated extension AutomationKind {
    /// What a typed value means, the way `readout` writes it: "-6", "+3 dB",
    /// "silent" for volume (on a stem's row as the change from untouched);
    /// "L 50", "R30", "centre", "-50" for pan; "800", "1.3k", "2.4 kHz",
    /// "off" for the filters. Nil for text that means nothing here.
    func value(fromText text: String, onStem: Bool) -> Double? {
        let words = text.lowercased().trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return nil }
        func number(_ s: String) -> Double? {
            let digits = s.filter { "0123456789.-+".contains($0) }
            return Double(digits.hasPrefix("+") ? String(digits.dropFirst()) : digits)
        }
        switch self {
        case .volume:
            if ["silent", "silence", "off", "-inf", "mute"].contains(words) { return Automation.silenceDB }
            guard let dB = number(words.replacingOccurrences(of: "db", with: "")) else { return nil }
            let value = onStem ? restValue + dB : dB
            return min(max(value, range.lowerBound), range.upperBound)
        case .pan:
            if ["c", "centre", "center", "mid", "0"].contains(words) { return 0 }
            let side: Double = words.hasPrefix("l") ? -1 : words.hasPrefix("r") ? 1 : 0
            guard let amount = number(words) else { return nil }
            let unit = abs(amount) > 1 ? amount / 100 : amount
            let value = side == 0 ? unit : side * abs(unit)
            return min(max(value, -1), 1)
        case .lowPass, .highPass:
            if ["off", "open", "none"].contains(words) { return restValue }
            guard var hertz = number(words.replacingOccurrences(of: "hz", with: "")), hertz > 0 else { return nil }
            if words.contains("k") { hertz *= 1000 }
            if self == .lowPass {
                // The inverse of 18 kHz · (1/200)^(1 − v).
                let v = 1 - log(min(hertz, 18_000) / 18_000) / log(1.0 / 200)
                return min(max(v, 0), 1)
            }
            // The inverse of 50 Hz · 240^v.
            let v = log(max(hertz, 50) / 50) / log(240)
            return min(max(v, 0), 1)
        }
    }
}

// MARK: - Over a marked stretch

nonisolated extension MixDocument {
    /// A stem preset over a marked stretch, anywhere in the clip: the stems
    /// it leaves out are silent from its start to its end, and play as they
    /// did on either side.
    mutating func applyStemPreset(_ preset: StemPreset, over range: ClipRange, grids: GridLookup) throws {
        guard let held = heldRange(range, grids: grids), let i = index(of: held.clip) else {
            throw EditError("Select at least a beat inside the clip.")
        }
        guard !clips[i].locked else {
            throw EditError("The clip is locked, so its automation cannot be changed. Unlock it first.")
        }
        let anchor = Double(clips[i].anchorBeat)
        let (low, high) = (held.start - anchor, held.end - anchor)
        let silent = Automation.silenceDB
        for stem in Stem.allCases where !preset.kept.contains(stem) {
            let curve = AutomationCurve(kind: .volume, automation: clips[i].parts[stem].automation)
            let (before, after) = (curve.value(at: low), curve.value(at: high))
            let kept = clips[i].parts[stem].automation.volume.filter { $0.beat < low - 1e-9 || $0.beat > high + 1e-9 }
            clips[i].parts[stem].automation.setNodes(.volume, kept + [
                AutomationNode(beat: low, value: before),
                AutomationNode(beat: low, value: silent),
                AutomationNode(beat: high, value: silent),
                AutomationNode(beat: high, value: after),
            ])
        }
    }

    /// A filter sweep over a marked stretch. Closing: from open at its start
    /// to closed at its end, then back to what was there - a build. Opening:
    /// from closed at its start to open at its end - a reveal.
    mutating func applyFilterSweep(_ sweep: FilterSweep, closing: Bool, over range: ClipRange,
                                   grids: GridLookup) throws {
        guard let held = heldRange(range, grids: grids), let i = index(of: held.clip) else {
            throw EditError("Select at least a beat inside the clip.")
        }
        guard !clips[i].locked else {
            throw EditError("The clip is locked, so its automation cannot be changed. Unlock it first.")
        }
        let kind = sweep.kind
        let anchor = Double(clips[i].anchorBeat)
        let (low, high) = (held.start - anchor, held.end - anchor)
        let curve = AutomationCurve(kind: kind, automation: clips[i].automation)
        let (before, after) = (curve.value(at: low), curve.value(at: high))
        let (from, to) = closing ? (kind.restValue, sweep.closed) : (sweep.closed, kind.restValue)
        let kept = clips[i].automation.nodes(kind).filter { $0.beat < low - 1e-9 || $0.beat > high + 1e-9 }
        clips[i].automation.setNodes(kind, kept + [
            AutomationNode(beat: low, value: before),
            AutomationNode(beat: low, value: from),
            AutomationNode(beat: high, value: to),
            AutomationNode(beat: high, value: after),
        ])
    }
}
