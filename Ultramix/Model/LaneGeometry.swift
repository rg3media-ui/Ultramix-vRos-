//
//  LaneGeometry.swift
//  Ultramix
//
//  How the timeline's height is shared among its lanes, and how an expanded
//  lane is shared among its rows: the clip's own on top, then one per stem.
//
//  By weight, not by measured heights: a lane counts 1, an expanded one 3
//  (its own row 1, each stem's a half), each held to a minimum, and what the
//  minimums take comes out of the others. With nothing expanded every lane
//  gets a third, as it always did. The timeline and the lane headers both
//  work their rows out from this, so they cannot drift apart - the headers
//  must not be given heights measured from the timeline (see LaneHeaders).
//
//  The timeline does not scroll vertically - the wheel's vertical travel is
//  its zoom - so three expanded lanes in a small window are tight; below
//  the minimums the lanes run past the bottom, as one did before.
//

import Foundation

nonisolated enum LaneGeometry {
    static let laneWeight = 1.0
    static let expandedWeight = 3.0
    static let minimumLane = 44.0
    /// A stem row is never thinner than this; the clip's row gets what the
    /// four leave, and never less than a collapsed lane's minimum.
    static let minimumStemRow = 18.0
    static var minimumExpanded: Double { minimumLane + Double(Stem.allCases.count) * minimumStemRow }

    /// What an expanded lane counts when it shows `stems` of the four stem
    /// rows: the clip's row and half a row for each - 3 with all four, as
    /// `expandedWeight` always was, and less with fewer, so a lane showing
    /// only its vocals does not take the room of one showing everything.
    static func expandedWeight(stems: Int) -> Double { laneWeight + 0.5 * Double(stems) }

    static func minimumExpanded(stems: Int) -> Double { minimumLane + Double(stems) * minimumStemRow }

    /// A lane folded away: a strip tall enough for its clips' names, so what
    /// is on it can still be seen and found, and no more.
    static let collapsedLane = 26.0

    /// Each lane's height, in the order given, sharing `total`. `stems` is
    /// how many stem rows an expanded lane shows; all four unless the
    /// timeline shows only some.
    ///
    /// `scales` are the lanes' own sizes, set by dragging a lane's lower
    /// edge: each multiplies its lane's weight, 1 where none is given.
    ///
    /// `collapsed` lanes are folded to `collapsedLane` whatever their size
    /// or stems, and the others share what is left.
    static func heights(total: Double, expanded: [Bool], stems: Int = Stem.allCases.count,
                        scales: [Double] = [], collapsed: [Bool] = []) -> [Double] {
        func folded(_ i: Int) -> Bool { i < collapsed.count && collapsed[i] }
        let weights = expanded.indices.map { i in
            (expanded[i] ? expandedWeight(stems: stems) : laneWeight) * (i < scales.count ? scales[i] : 1)
        }
        let minimums = expanded.map { $0 ? minimumExpanded(stems: stems) : minimumLane }
        var fixed = expanded.indices.map { folded($0) ? collapsedLane : nil as Double? }
        // Whichever lane its share leaves under its minimum gets the
        // minimum, and the rest is shared again among the others.
        while true {
            let free = expanded.indices.filter { fixed[$0] == nil }
            guard !free.isEmpty else { break }
            let left = total - fixed.compactMap { $0 }.reduce(0, +)
            let weight = free.reduce(0) { $0 + weights[$1] }
            let short = free.filter { left * weights[$0] / weight < minimums[$0] }
            if short.isEmpty {
                return expanded.indices.map { fixed[$0] ?? left * weights[$0] / weight }
            }
            for i in short { fixed[i] = minimums[i] }
        }
        return fixed.map { $0 ?? 0 }
    }

    /// An expanded lane of `height`: the clip's row and each stem row's,
    /// adding up to `height`. A third for the clip, a sixth each for the
    /// stems; where a third is under a lane's minimum, the clip's row keeps
    /// the minimum and the stems share the rest.
    ///
    /// With fewer than four stem rows shown, each still gets half the
    /// clip's share: one stem alone has a third of the lane to draw in.
    ///
    /// `stemScale` makes the stem rows bigger or smaller against the clip's
    /// row: 1 is the half of it above.
    static func rows(laneHeight height: Double, stems count: Int = Stem.allCases.count,
                     stemScale: Double = 1) -> (clip: Double, stem: Double) {
        guard count > 0 else { return (height, 0) }
        let stems = Double(count)
        let each = 0.5 * stemScale
        var stem = height * each / (laneWeight + each * stems)
        if height - stems * stem < minimumLane { stem = max(minimumStemRow, (height - minimumLane) / stems) }
        return (height - stems * stem, stem)
    }

    /// How far a lane's size may go either way.
    static let scaleRange = 0.25...8.0
    /// The stem rows' sizes on offer: small, as they open, large, larger.
    static let stemScales: [(title: String, scale: Double)] = [("Small", 0.6), ("Medium", 1), ("Large", 2), ("Extra Large", 3.5)]

    /// The scale that gives the lane at `index` the height `target`, the
    /// others keeping theirs as weights - what a drag on its lower edge
    /// sets. `heights` shares `total` by weight, so a lane of weight w among
    /// others weighing W gets total · w / (W + w); this is that solved for
    /// w. Held to `scaleRange`, and to leave every other lane its minimum.
    static func scale(forHeight target: Double, at index: Int, total: Double, expanded: [Bool],
                      stems: Int = Stem.allCases.count, scales: [Double], collapsed: [Bool] = []) -> Double {
        guard expanded.indices.contains(index), total > 0 else { return 1 }
        func folded(_ i: Int) -> Bool { i < collapsed.count && collapsed[i] }
        // Folded lanes take their strip and no part in the sharing.
        let open = expanded.indices.filter { !folded($0) }
        let total = total - Double(expanded.count - open.count) * collapsedLane
        guard open.contains(index), total > 0 else { return index < scales.count ? scales[index] : 1 }
        let base = expanded.map { $0 ? expandedWeight(stems: stems) : laneWeight }
        let weights = base.indices.map { $0 < scales.count ? base[$0] * scales[$0] : base[$0] }
        let others = open.filter { $0 != index }.reduce(0) { $0 + weights[$1] }
        let room = total - open.filter { $0 != index }
            .reduce(0) { $0 + (expanded[$1] ? minimumExpanded(stems: stems) : minimumLane) }
        let lowest = expanded[index] ? minimumExpanded(stems: stems) : minimumLane
        let height = min(max(target, lowest), max(lowest, room))
        guard others > 0, height < total else { return scaleRange.upperBound }
        let weight = height * others / (total - height)
        return min(max(weight / base[index], scaleRange.lowerBound), scaleRange.upperBound)
    }
}
