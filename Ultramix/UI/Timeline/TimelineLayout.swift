//
//  TimelineLayout.swift
//  Ultramix
//
//  Where things are on the timeline: beats to pixels and back, which lane a
//  point is in, where an automation value sits in its lane. One struct for the
//  drawing and the hit-testing both, so what is drawn at a place is what a
//  click at that place finds.
//

import SwiftUI

enum TimelineTool: String, CaseIterable, Identifiable {
    case clips, volume, pan, lowPass, highPass

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clips: "Clips"
        case .volume: "Volume"
        case .pan: "Pan"
        case .lowPass: "LPF"
        case .highPass: "HPF"
        }
    }

    /// On the side pane's Show switch.
    var chip: String {
        switch self {
        case .clips: "CLIP"
        case .volume: "VOL"
        case .pan: "PAN"
        case .lowPass: "LPF"
        case .highPass: "HPF"
        }
    }

    /// What the Show switch does, for its tip.
    var chipHelp: String {
        let again = " Click again to put it away and go back to moving and cutting tracks."
        switch self {
        case .clips:
            return "Tracks: move them by their title strip, select parts by dragging in their body."
        case .volume:
            return "Volume: the volume line and its dots are always on the tracks - drag a dot, or drag the line up or down to pull a new one out. Switch this on for finer work: click anywhere on a track to add a dot, drag across to select several, or draw a repeating shape." + again
        case .pan:
            return "Pan: show the left-right line on every track - click on it to add a dot, drag dots up and down." + again
        case .lowPass:
            return "Low-pass filter: show its line on every track - at the top it is open, lower down it takes the highs away. Click on the line to add a dot, drag dots up and down." + again
        case .highPass:
            return "High-pass filter: show its line on every track - at the bottom it is off, higher up it takes the lows away. Click on the line to add a dot, drag dots up and down." + again
        }
    }

    var kind: AutomationKind? {
        switch self {
        case .clips: nil
        case .volume: .volume
        case .pan: .pan
        case .lowPass: .lowPass
        case .highPass: .highPass
        }
    }
}

enum DrawStyle: String, CaseIterable, Identifiable {
    case nodes, step, sine, triangle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nodes: "Nodes"
        case .step: "Step"
        case .sine: "Sine"
        case .triangle: "Triangle"
        }
    }

    var shape: GestureShape? {
        switch self {
        case .nodes: nil
        case .step: .step
        case .sine: .sine
        case .triangle: .triangle
        }
    }
}

enum LaneStyle {
    /// A lane by its number, from 1 - as the user counts them.
    static func number(_ lane: Int) -> String { "\(lane + 1)" }

    /// The colour a lane draws in: the one chosen in the mix, or the lane's
    /// own. Every place that colours something by its lane asks here, with
    /// the document's lanes, so a chosen colour reaches all of them at once.
    static func color(_ lane: Int, _ lanes: [LaneSettings]) -> Color {
        color(hex: hex(lane, lanes))
    }

    /// The hex behind `color(_:_:)`.
    static func hex(_ lane: Int, _ lanes: [LaneSettings]) -> String {
        (lanes.indices.contains(lane) ? lanes[lane].color : nil)
            ?? LaneSettings.defaultColor(lane)
    }

    static func color(hex: String) -> Color {
        guard let rgb = HexColor.components(hex) else { return .gray }
        return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}

struct TimelineLayout {
    static let rulerHeight: CGFloat = 26
    /// The strip of transition bars, between the ruler and the tempo lane.
    static let transitionHeight: CGFloat = 18
    /// The tempo lane open, and folded down to a strip that still shows
    /// the curve and its points.
    static let tempoOpenHeight: CGFloat = 110
    static let tempoFoldedHeight: CGFloat = 30
    /// Room before beat 0, so the first clip's edge can be grabbed.
    static let leadingPad: CGFloat = 12

    var pixelsPerBeat: Double
    var scrollX: CGFloat
    var size: CGSize
    /// Which lane each row shows, top to bottom. A, B, C in a mix; the live
    /// set reorders them (see LiveSet.compacted). Everything that places a
    /// lane or finds one under the pointer goes through here, so drawing,
    /// hits and drops follow the order together.
    var laneOrder: [Int] = Array(0..<Clip.defaultLanes)
    /// The lanes shown with a row per stem under each clip (LaneGeometry).
    var expanded: Set<Int> = []
    /// Which stems an expanded lane has a row for, top to bottom: all four,
    /// or the ones switched on in the bar above the ruler. Never empty.
    var stems: [Stem] = Stem.allCases
    /// The lanes folded away to a strip (LaneGeometry.collapsedLane). None
    /// of them is expanded.
    var collapsed: Set<Int> = []
    /// Each lane's own size, by lane, set by dragging its lower edge
    /// (LaneGeometry); 1 where none is set.
    var laneScales: [Int: Double] = [:]
    /// How big the stem rows are against the clip's row.
    var stemScale: Double = 1
    var tempoHeight: CGFloat = TimelineLayout.tempoOpenHeight

    /// Where the clip lanes begin.
    var lanesTop: CGFloat { Self.rulerHeight + Self.transitionHeight + tempoHeight }

    /// The strip under the last lane where "+ Lane" sits in the header.
    static let addLaneHeight: CGFloat = 28

    /// The height the lanes share.
    var lanesHeight: Double { Double(size.height - lanesTop - Self.addLaneHeight) }

    /// The lanes' sizes in row order, for LaneGeometry.
    var scalesInOrder: [Double] { laneOrder.map { laneScales[$0] ?? 1 } }

    /// Which rows are folded away, in row order, for LaneGeometry.
    var collapsedInOrder: [Bool] { laneOrder.map { collapsed.contains($0) } }

    /// Each row's height, top to bottom.
    private var heights: [CGFloat] {
        LaneGeometry.heights(total: lanesHeight, expanded: laneOrder.map { expanded.contains($0) },
                             stems: stems.count, scales: scalesInOrder, collapsed: collapsedInOrder)
            .map { CGFloat($0) }
    }

    /// The lane whose lower edge is within a few points of `y`, for the
    /// drag that sizes it. Only the band under the clips - they are inset
    /// from their lane - so a clip is never taken for an edge.
    func laneEdge(atY y: CGFloat) -> Int? {
        // A folded lane has no size to drag.
        laneOrder.first { !collapsed.contains($0) && abs(laneRect($0).maxY - y) <= 3 }
    }

    var transitionRect: CGRect {
        CGRect(x: 0, y: Self.rulerHeight, width: size.width, height: Self.transitionHeight)
    }

    var tempoRect: CGRect {
        CGRect(x: 0, y: Self.rulerHeight + Self.transitionHeight, width: size.width, height: tempoHeight)
    }

    /// A transition bar's box in the strip.
    func rect(for mark: PlacedMark) -> CGRect {
        let strip = transitionRect.insetBy(dx: 0, dy: 3)
        return CGRect(x: x(mark.start), y: strip.minY, width: CGFloat((mark.end - mark.start) * pixelsPerBeat),
                      height: strip.height)
    }

    func laneRect(_ lane: Int) -> CGRect {
        let row = laneOrder.firstIndex(of: lane) ?? lane
        let heights = heights
        let top = heights.prefix(row).reduce(lanesTop, +)
        return CGRect(x: 0, y: top, width: size.width, height: row < heights.count ? heights[row] : 0)
    }

    func lane(atY y: CGFloat) -> Int? {
        guard y >= lanesTop else { return nil }
        var top = lanesTop
        for (row, height) in heights.enumerated() {
            if y < top + height { return laneOrder[row] }
            top += height
        }
        return nil
    }

    /// One row of a lane: the clip's own (`part` nil) - the whole lane when
    /// it is not expanded - or a stem's under it.
    func rowRect(_ lane: Int, part: Stem?) -> CGRect {
        let rect = laneRect(lane)
        guard expanded.contains(lane) else { return rect }
        let rows = LaneGeometry.rows(laneHeight: Double(rect.height), stems: stems.count, stemScale: stemScale)
        let clip = CGFloat(rows.clip), stem = CGFloat(rows.stem)
        guard let part else { return CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: clip) }
        // A stem whose row is switched off has none: an empty box at the
        // lane's foot, which nothing is drawn in and no click lands on.
        guard let row = stems.firstIndex(of: part) else {
            return CGRect(x: rect.minX, y: rect.maxY, width: rect.width, height: 0)
        }
        return CGRect(x: rect.minX, y: rect.minY + clip + CGFloat(row) * stem, width: rect.width, height: stem)
    }

    /// The stem whose row holds `y` in an expanded lane; nil in the clip's
    /// row, or in a lane that is not expanded.
    func part(atY y: CGFloat, lane: Int) -> Stem? {
        guard expanded.contains(lane) else { return nil }
        return stems.first { rowRect(lane, part: $0).minY <= y && y < rowRect(lane, part: $0).maxY }
    }

    func x(_ beat: Double) -> CGFloat {
        CGFloat(beat * pixelsPerBeat) + Self.leadingPad - scrollX
    }

    func beat(_ x: CGFloat) -> Double {
        Double(x + scrollX - Self.leadingPad) / pixelsPerBeat
    }

    var visibleBeats: ClosedRange<Double> {
        beat(0)...beat(size.width)
    }

    static func contentWidth(endBeat: Double, pixelsPerBeat: Double, viewport: CGFloat) -> CGFloat {
        max(viewport, CGFloat((endBeat + 64) * pixelsPerBeat) + leadingPad + viewport * 0.5)
    }

    /// A clip's box in its lane.
    func rect(for geometry: ClipGeometry, lane: Int) -> CGRect {
        // A folded lane is little more than its clips' names: less margin.
        let box = laneRect(lane).insetBy(dx: 0, dy: collapsed.contains(lane) ? 2 : 5)
        return CGRect(x: x(geometry.start), y: box.minY,
                      width: CGFloat(geometry.length * pixelsPerBeat), height: box.height)
    }

    // MARK: - Automation values

    /// Where a row's automation values run: the row, less a margin - a
    /// smaller one in a stem's thin row.
    private func valueBox(_ lane: Int, _ part: Stem?) -> CGRect {
        rowRect(lane, part: part).insetBy(dx: 0, dy: part != nil || collapsed.contains(lane) ? 3 : 10)
    }

    func y(value: Double, kind: AutomationKind, lane: Int, part: Stem? = nil) -> CGFloat {
        let box = valueBox(lane, part)
        let unit: Double
        switch kind {
        case .volume: unit = Automation.faderTravel(dB: value)
        case .pan: unit = (value + 1) / 2
        case .lowPass, .highPass: unit = min(max(value, 0), 1)
        }
        return box.maxY - CGFloat(unit) * box.height
    }

    /// The value at height `y`, with a small detent at the natural resting
    /// place of each kind - unity volume, centre pan, a filter out (the top
    /// of a low-pass lane, the bottom of a high-pass one) - so the
    /// hand can find it without aiming.
    func value(atY y: CGFloat, kind: AutomationKind, lane: Int, part: Stem? = nil) -> Double {
        let box = valueBox(lane, part)
        let unit = Double(min(max((box.maxY - y) / box.height, 0), 1))
        switch kind {
        case .volume:
            return abs(unit - 0.5) < 0.012 ? 0 : (Automation.dB(faderTravel: unit) * 10).rounded() / 10
        case .pan:
            let value = unit * 2 - 1
            return abs(value) < 0.04 ? 0 : (value * 100).rounded() / 100
        case .lowPass:
            return unit > 0.98 ? 1 : (unit * 100).rounded() / 100
        case .highPass:
            return unit < 0.02 ? 0 : (unit * 100).rounded() / 100
        }
    }

    /// The values between two heights in a lane, lowest first - exactly,
    /// without the detents and rounding of `value(atY:)`, which would move
    /// a selection rectangle's edges. The bottom of a volume lane is silence.
    func valueRange(fromY a: CGFloat, toY b: CGFloat, kind: AutomationKind, lane: Int,
                    part: Stem? = nil) -> ClosedRange<Double> {
        let box = valueBox(lane, part)
        func value(_ y: CGFloat) -> Double {
            let unit = Double(min(max((box.maxY - y) / box.height, 0), 1))
            switch kind {
            case .volume: return Automation.dB(faderTravel: unit)
            case .pan: return unit * 2 - 1
            case .lowPass, .highPass: return unit
            }
        }
        let low = value(max(a, b))
        let high = value(min(a, b))
        return min(low, high)...max(low, high)
    }
}
