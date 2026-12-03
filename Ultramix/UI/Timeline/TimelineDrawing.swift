//
//  TimelineDrawing.swift
//  Ultramix
//
//  Everything static on the timeline in one Canvas: grid, ruler, the tempo
//  curve with its points, the clips with their waveforms, the automation
//  curves. The playhead is not here - it moves sixty times a second and lives
//  in its own overlay, so moving it never redraws any of this.
//
//  Only what is visible is drawn: waveforms column by column from the pyramid
//  level with about a bucket per pixel, curves sampled every two pixels. A
//  redraw costs by the window's width, not the length of the mix.
//

import SwiftUI

struct ClipDrawItem {
    let id: UUID
    let trackID: UUID
    let lane: Int
    let geometry: ClipGeometry
    let segments: [ClipSegment]
    let title: String
    let sourceBPM: Double
    let targetBPM: Double?
    let tempoAnchorBeat: Int
    let rampStartBeat: Int?
    let waveform: Waveform?
    let selected: Bool
    let muted: Bool
    let locked: Bool
    let looping: Bool
    let outOfRange: Bool
    let gainDB: Double
    let pitch: PitchShift
    /// The clip's bar one on the timeline, exactly (Clip.origin).
    let origin: Double
    /// In the clip's own beats; add `origin` for the timeline.
    let automation: ClipAutomation
    /// Its stems as they play - the lane's stem switches on top - drawn as
    /// rows under it when its lane is expanded.
    let parts: ClipParts
    let expanded: Bool
    /// The stems' waveforms, in the order of `Stem.allCases`; nil until the
    /// track is separated and they are loaded.
    let stemWaveforms: [Waveform]?
    /// How far the track's separation has got, while it runs.
    let separating: Double?
    /// Whether the track has stems of this separator's - from the library,
    /// not the disk, so drawing stats no files.
    let separated: Bool
    /// The stem row picked on this clip, if it is selected on one.
    let selectedPart: Stem?
    /// The track's grid when it is warped (Warp.swift): the waveform is
    /// then drawn piece by piece, each at its own tempo. Nil for a track
    /// that holds one tempo, which is drawn as it always was.
    var warped: SourceGrid? = nil
    /// The stems its lane has a row for when expanded (TimelineLayout.stems).
    var stems: [Stem] = Stem.allCases
    /// Its song's sections where they lie on the timeline (SongSections);
    /// empty while sections are not shown or not read yet.
    var sections: [PlacedSection] = []

    /// The automation of a row: the clip's own, or a stem's.
    func automation(_ part: Stem?) -> ClipAutomation {
        part.map { parts[$0].automation } ?? automation
    }

    /// The rows it draws automation in: its own, and its stems' when expanded.
    var rows: [Stem?] { expanded ? [nil] + stems.map { $0 } : [nil] }
}

/// A step, sine or triangle being dragged out, before it is committed.
struct DraftGesture {
    var clip: UUID
    var lane: Int
    /// The stem row it is drawn on; nil for the clip's own.
    var part: Stem? = nil
    /// As dragged, in timeline beats - what is committed.
    var drawn: AutomationGesture
    /// In the clip's own beats and cut to the clip - what is drawn.
    var gesture: AutomationGesture
}

/// What the Canvas draws, gathered once per update.
struct TimelineSnapshot {
    var clips: [ClipDrawItem] = []
    var tempo: TempoMap
    /// The master tempo while it is locked: every tempo point sits on it.
    var master: Double?
    /// The tempo the mix opens at, where the start of the mix has a point
    /// of its own to drag (MixDocument.hasOpeningPoint) - nil under a
    /// locked master, where every point is the master.
    var opening: Double?
    /// The tempo lane's range as a drag on one of its points began. Held
    /// while the drag lasts, and only widened: fitted again on every step,
    /// a flat line stayed in the middle of the lane however far its point
    /// was dragged, and the point looked as if it could not be moved.
    var tempoHold: ClosedRange<Double>?
    var curves: [LanePlan]
    /// Each lane's stems' curves, `[lane][stem.rawValue]`, for the rows.
    var partCurves: [[LanePlan]]
    var laneMask: Int
    var tool: TimelineTool
    var draft: DraftGesture?
    var selection: AutomationSelection?
    var marquee: CGRect?
    /// The accent colour to draw with - a Canvas cannot read the
    /// environment, so it is carried in here (see AppAccent).
    var accent: Color
    /// Each lane's colour, from the mix - worked out once here, since the
    /// Canvas cannot reach the session.
    var laneColors: [Color]
    /// The transition bars, the one picked, and one being drawn (timeline
    /// beats).
    var marks: [PlacedMark]
    var selectedMark: MarkRef?
    var draftMark: ClosedRange<Double>?
    /// The stretch of a clip marked for Copy, Cut and Delete, as dragged -
    /// timeline beats (RangeEdit.swift).
    var range: ClipRange?
    /// Every stretch marked, one per clip (the last of them is `range`).
    var ranges: [ClipRange] = []
    /// The point being dragged: its value is written beside it.
    var readout: NodeReadout?
    /// Stem Focus is on: a stem's tag pushed up reads as the others' drop.
    var stemFocus = false

    init(session: MixSession, library: Library, tool: TimelineTool, draft: DraftGesture?,
         selection: AutomationSelection? = nil, marquee: CGRect? = nil, accent: Color = .accentColor,
         draftMark: ClosedRange<Double>? = nil, readout: NodeReadout? = nil,
         tempoHold: ClosedRange<Double>? = nil) {
        self.readout = readout
        self.tempoHold = tempoHold
        range = session.rangeSelection
        ranges = session.rangeSelections
        stemFocus = session.stemFocus
        self.selection = selection
        self.marquee = marquee
        self.accent = accent
        self.draftMark = draftMark
        selectedMark = session.selectedMark
        marks = session.document.placedMarks(session.grids)
        let document = session.document
        tempo = session.tempo
        master = document.masterLocked ? document.masterBPM : nil
        opening = master == nil && document.hasOpeningPoint ? document.projectBPM : nil
        laneColors = (0..<Clip.maxLanes).map { LaneStyle.color($0, document.lanes) }
        laneMask = session.laneMask
        self.tool = tool
        self.draft = draft
        let grids = session.grids
        var curves = session.plan?.lanes
            ?? (0..<Clip.maxLanes).map { LanePlan(document: document, lane: $0, grids: grids) }
        var partCurves = session.plan?.partLanes ?? (0..<Clip.maxLanes).map { lane in
            Stem.allCases.map { LanePlan(document: document, lane: lane, grids: grids, part: $0) }
        }
        if let draft {
            // The row being drawn on, with the gesture in it.
            var withDraft = document
            if let i = withDraft.clips.firstIndex(where: { $0.id == draft.clip }) {
                if let part = draft.part {
                    withDraft.clips[i].parts[part].automation.gestures.append(draft.gesture)
                } else {
                    withDraft.clips[i].automation.gestures.append(draft.gesture)
                }
            }
            if let part = draft.part {
                partCurves[draft.lane][part.rawValue] = LanePlan(document: withDraft, lane: draft.lane, grids: grids, part: part)
            } else {
                curves[draft.lane] = LanePlan(document: withDraft, lane: draft.lane, grids: grids)
            }
        }
        self.curves = curves
        self.partCurves = partCurves
        let outOfRange = session.plan?.outOfRange ?? []
        for clip in document.clips {
            guard let track = library.track(clip.trackID), let grid = track.grid else { continue }
            let geometry = ClipGeometry(clip: clip, grid: grid)
            var sections: [PlacedSection] = []
            if session.showSections {
                let known = library.sections(for: clip.trackID)
                if !known.isEmpty {
                    sections = SectionRules.placed(
                        known, duration: min(library.grid(for: clip.trackID)?.soundEndSeconds ?? grid.durationSeconds, grid.durationSeconds),
                        pieces: geometry.segments().flatMap { grid.pieces(of: $0) })
                }
            }
            clips.append(ClipDrawItem(
                id: clip.id, trackID: clip.trackID, lane: clip.lane, geometry: geometry, segments: geometry.segments(),
                title: track.displayName, sourceBPM: grid.bpm, targetBPM: clip.targetBPM,
                tempoAnchorBeat: clip.tempoAnchorBeat, rampStartBeat: clip.rampStartBeat,
                waveform: library.waveforms[clip.trackID],
                selected: session.selection.contains(clip.id), muted: clip.muted,
                locked: clip.locked, looping: clip.looping, outOfRange: outOfRange.contains(clip.id), gainDB: clip.gainDB,
                pitch: clip.pitch, origin: clip.origin, automation: clip.automation,
                parts: session.document.playedParts(clip), expanded: session.expandedLanes.contains(clip.lane),
                stemWaveforms: library.stemWaveforms[clip.trackID], separating: library.separating[clip.trackID],
                separated: track.stems?.isCurrent == true,
                selectedPart: session.selection.contains(clip.id) ? session.selectedPart : nil,
                warped: grid.isWarped ? grid : nil, stems: session.shownStems, sections: sections))
        }
    }
}

enum TimelineDrawing {

    static func draw(_ context: inout GraphicsContext, size: CGSize, snapshot: TimelineSnapshot, layout: TimelineLayout) {
        background(&context, size, snapshot, layout)
        grid(&context, size, layout)
        ruler(&context, size, layout)
        transitionStrip(&context, size, snapshot, layout)
        tempoLane(&context, size, snapshot, layout)
        for clip in snapshot.clips {
            self.clip(&context, clip, snapshot.laneColors[clip.lane], size, layout)
        }
        automation(&context, size, snapshot, layout)
        markSpan(&context, size, snapshot, layout)
        clipRange(&context, snapshot, layout)
    }

    /// The marked stretch of a clip: lit, with an edge at either end, over
    /// the clip's whole height - its stem rows included, since a stretch is
    /// cut out of all of them together. (A clip's title bar is dark in
    /// every tool - `clip` draws it - so nothing sets it off here.)
    private static func clipRange(_ context: inout GraphicsContext, _ snapshot: TimelineSnapshot,
                                  _ layout: TimelineLayout) {
        // Every marked stretch - one per clip, an outro on one and an intro
        // on another for a transition between them.
        for range in snapshot.ranges where range.end > range.start {
            guard let clip = snapshot.clips.first(where: { $0.id == range.clip }) else { continue }
            let rect = layout.rect(for: clip.geometry, lane: clip.lane)
            let x0 = max(layout.x(range.start), rect.minX)
            let x1 = min(layout.x(range.end), rect.maxX)
            guard x1 > x0 else { continue }
            let lit = CGRect(x: x0, y: rect.minY, width: x1 - x0, height: rect.height)
            context.fill(Path(lit), with: .color(Color.white.opacity(0.2)))
            context.stroke(Path(lit), with: .color(snapshot.accent), lineWidth: 1.5)
        }
    }

    // MARK: - Background and grid

    private static func background(_ context: inout GraphicsContext, _ size: CGSize,
                                   _ snapshot: TimelineSnapshot, _ layout: TimelineLayout) {
        // The app's own ground under everything (AppTheme): darker than the
        // window's in the dark, so the lanes' colours carry.
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(AppTheme.ground))
        context.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: TimelineLayout.rulerHeight)),
                     with: .color(AppTheme.panel))
        context.fill(Path(layout.tempoRect), with: .color(Color.primary.opacity(0.02)))
        var separators = Path()
        var bottom = layout.lanesTop
        for lane in layout.laneOrder {
            let rect = layout.laneRect(lane)
            let audible = snapshot.laneMask & (1 << lane) != 0
            context.fill(Path(rect), with: .color(audible ? snapshot.laneColors[lane].opacity(0.045) : Color.black.opacity(0.22)))
            separators.move(to: CGPoint(x: 0, y: rect.minY))
            separators.addLine(to: CGPoint(x: size.width, y: rect.minY))
            bottom = max(bottom, rect.maxY)
        }
        // Under the last lane, the strip beside "+ Lane" stays empty.
        separators.move(to: CGPoint(x: 0, y: bottom))
        separators.addLine(to: CGPoint(x: size.width, y: bottom))
        for y in [TimelineLayout.rulerHeight, layout.tempoRect.minY] {
            separators.move(to: CGPoint(x: 0, y: y))
            separators.addLine(to: CGPoint(x: size.width, y: y))
        }
        context.stroke(separators, with: .color(Color.primary.opacity(0.09)), lineWidth: 1)
    }

    /// Every how many bars a line (or label) goes, so that they are at least
    /// `minimum` pixels apart.
    static func barStep(barWidth: Double, minimum: Double) -> Int {
        for step in [1, 2, 4, 8, 16, 32, 64, 128, 256] where Double(step) * barWidth >= minimum { return step }
        return 512
    }

    private static func barRange(_ layout: TimelineLayout) -> ClosedRange<Int> {
        let visible = layout.visibleBeats
        let first = max(0, Int((visible.lowerBound / 4).rounded(.down)))
        let last = max(first, Int((visible.upperBound / 4).rounded(.up)))
        return first...last
    }

    private static func grid(_ context: inout GraphicsContext, _ size: CGSize, _ layout: TimelineLayout) {
        let barWidth = layout.pixelsPerBeat * 4
        let lineStep = barStep(barWidth: barWidth, minimum: 7)
        let strongStep = barStep(barWidth: barWidth, minimum: 56)
        let bars = barRange(layout)
        let top = TimelineLayout.rulerHeight
        var faint = Path()
        var strong = Path()
        var bar = bars.lowerBound - bars.lowerBound % lineStep
        while bar <= bars.upperBound {
            let x = layout.x(Double(bar * 4))
            if bar % strongStep == 0 {
                strong.move(to: CGPoint(x: x, y: top))
                strong.addLine(to: CGPoint(x: x, y: size.height))
            } else {
                faint.move(to: CGPoint(x: x, y: top))
                faint.addLine(to: CGPoint(x: x, y: size.height))
            }
            bar += lineStep
        }
        if layout.pixelsPerBeat >= 12 {
            let visible = layout.visibleBeats
            for beat in max(0, Int(visible.lowerBound))...max(0, Int(visible.upperBound)) where beat % 4 != 0 {
                let x = layout.x(Double(beat))
                faint.move(to: CGPoint(x: x, y: layout.lanesTop))
                faint.addLine(to: CGPoint(x: x, y: size.height))
            }
        }
        context.stroke(faint, with: .color(Color.primary.opacity(0.05)), lineWidth: 1)
        context.stroke(strong, with: .color(Color.primary.opacity(0.13)), lineWidth: 1)
    }

    private static func ruler(_ context: inout GraphicsContext, _ size: CGSize, _ layout: TimelineLayout) {
        let barWidth = layout.pixelsPerBeat * 4
        let labelStep = barStep(barWidth: barWidth, minimum: 56)
        let bars = barRange(layout)
        var ticks = Path()
        var bar = bars.lowerBound - bars.lowerBound % labelStep
        while bar <= bars.upperBound {
            let x = layout.x(Double(bar * 4))
            ticks.move(to: CGPoint(x: x, y: 14))
            ticks.addLine(to: CGPoint(x: x, y: TimelineLayout.rulerHeight))
            context.draw(Text("\(bar + 1)").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary),
                         at: CGPoint(x: x + 3, y: 3), anchor: .topLeading)
            bar += labelStep
        }
        if layout.pixelsPerBeat >= 5 {
            let visible = layout.visibleBeats
            for beat in max(0, Int(visible.lowerBound))...max(0, Int(visible.upperBound)) where beat % 4 != 0 {
                let x = layout.x(Double(beat))
                ticks.move(to: CGPoint(x: x, y: 21))
                ticks.addLine(to: CGPoint(x: x, y: TimelineLayout.rulerHeight))
            }
        }
        context.stroke(ticks, with: .color(Color.primary.opacity(0.35)), lineWidth: 1)
    }

    // MARK: - Transition bars

    /// The strip under the ruler: a bar per transition, named by its style
    /// where there is room, the picked one stronger, grips at both ends.
    private static func transitionStrip(_ context: inout GraphicsContext, _ size: CGSize,
                                        _ snapshot: TimelineSnapshot, _ layout: TimelineLayout) {
        let accent = snapshot.accent
        for mark in snapshot.marks {
            let rect = layout.rect(for: mark)
            guard rect.maxX >= 0, rect.minX <= size.width else { continue }
            let picked = mark.ref == snapshot.selectedMark
            let shape = Path(roundedRect: rect, cornerRadius: 3)
            // Neutral until picked: the accent marks what is selected, and a
            // strip of accent bars said nothing about any of them.
            let tone = picked ? accent : Color.primary
            context.fill(shape, with: .color(tone.opacity(mark.locked ? 0.08 : picked ? 0.55 : 0.16)))
            context.stroke(shape, with: .color(tone.opacity(mark.locked ? 0.25 : picked ? 1 : 0.45)),
                           lineWidth: picked ? 1.5 : 1)
            if !mark.locked && rect.width > 14 {
                var grips = Path()
                for x in [rect.minX + 3, rect.maxX - 3] {
                    grips.move(to: CGPoint(x: x, y: rect.minY + 3))
                    grips.addLine(to: CGPoint(x: x, y: rect.maxY - 3))
                }
                context.stroke(grips, with: .color(Color.primary.opacity(0.5)), lineWidth: 1)
            }
            let title = context.resolve((mark.locked ? Text("\(Image(systemName: "lock.fill")) \(mark.title)") : Text(mark.title))
                .font(.system(size: 10, weight: .medium)).foregroundStyle(Color.primary.opacity(0.85)))
            let titleSize = title.measure(in: CGSize(width: 400, height: rect.height))
            let left = max(rect.minX, 0) + 8
            if min(rect.maxX, size.width) - left - 8 >= titleSize.width {
                context.draw(title, at: CGPoint(x: left, y: rect.midY), anchor: .leading)
            }
        }
        if let draft = snapshot.draftMark {
            let strip = layout.transitionRect.insetBy(dx: 0, dy: 3)
            let rect = CGRect(x: layout.x(draft.lowerBound), y: strip.minY,
                              width: CGFloat((draft.upperBound - draft.lowerBound) * layout.pixelsPerBeat),
                              height: strip.height)
            let shape = Path(roundedRect: rect, cornerRadius: 3)
            context.fill(shape, with: .color(accent.opacity(0.2)))
            context.stroke(shape, with: .color(accent), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        }
    }

    /// The picked bar's range down through the lanes, so what it covers -
    /// and what deleting it would clear - is in sight.
    private static func markSpan(_ context: inout GraphicsContext, _ size: CGSize,
                                 _ snapshot: TimelineSnapshot, _ layout: TimelineLayout) {
        let range = snapshot.draftMark
            ?? snapshot.marks.first { $0.ref == snapshot.selectedMark }.map { $0.start...$0.end }
        guard let range else { return }
        let (x0, x1) = (layout.x(range.lowerBound), layout.x(range.upperBound))
        guard x1 >= 0, x0 <= size.width else { return }
        let top = layout.lanesTop
        context.fill(Path(CGRect(x: x0, y: top, width: x1 - x0, height: size.height - top)),
                     with: .color(snapshot.accent.opacity(0.07)))
        var edges = Path()
        for x in [x0, x1] {
            edges.move(to: CGPoint(x: x, y: layout.transitionRect.maxY))
            edges.addLine(to: CGPoint(x: x, y: size.height))
        }
        context.stroke(edges, with: .color(snapshot.accent.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
    }

    // MARK: - The number beside a point

    /// Where a point's value tag is drawn: to the right of the point and
    /// above it, clear of the pointer; to the left near the right edge, and
    /// below near the top, so it is never cut off. Shared with the timeline
    /// panel, which takes a click on the tag as "type this value in" - so
    /// what is clicked is what is drawn.
    static func nodeTag(at point: CGPoint, textSize: CGSize, in size: CGSize) -> CGRect {
        let box = CGSize(width: textSize.width + 10, height: textSize.height + 4)
        let right = point.x + 12 + box.width <= size.width
        let above = point.y - 10 - box.height >= TimelineLayout.rulerHeight
        return CGRect(origin: CGPoint(x: right ? point.x + 12 : point.x - 12 - box.width,
                                      y: above ? point.y - 10 - box.height : point.y + 10), size: box)
    }

    /// The size of a tag's text, near enough for telling a click on it: the
    /// panel cannot measure text as the Canvas does. 11-point semibold with
    /// fixed-width digits runs about 6.7 points a character.
    static func nodeTagTextSize(_ words: String) -> CGSize {
        CGSize(width: CGFloat(words.count) * 6.7, height: 14)
    }

    /// The tempo points the strip draws, in the order it labels them: where
    /// the mix opens (no clip), then one per clip in view.
    static func tempoPoints(_ snapshot: TimelineSnapshot, _ layout: TimelineLayout)
        -> [(clip: UUID?, bpm: Double, x: CGFloat)]
    {
        var points: [(clip: UUID?, bpm: Double, x: CGFloat)] = []
        if let opening = snapshot.opening {
            let px = layout.x(0)
            if px > -12, px < layout.size.width + 12 { points.append((nil, opening, px)) }
        }
        for clip in snapshot.clips {
            let px = layout.x(Double(clip.tempoAnchorBeat))
            guard px > -12, px < layout.size.width + 12 else { continue }
            points.append((clip.id, snapshot.master ?? clip.targetBPM ?? clip.sourceBPM, px))
        }
        return points
    }

    /// Where each tempo point's number is written, by the same placing as
    /// the drawing's, with the text sizes guessed (a 9.5-point number of six
    /// figures is about 29 by 12 - measured off the screen; guessed wider,
    /// a number beside a neighbouring point was taken to have no room and
    /// looked for above it): for telling a click on a number. Nothing
    /// for a number left out, or for a strip folded too low to carry any.
    static func tempoLabelRects(_ snapshot: TimelineSnapshot, _ layout: TimelineLayout) -> [(clip: UUID?, rect: CGRect)] {
        guard layout.tempoRect.height >= 60 else { return [] }
        let scale = tempoScale(snapshot, layout)
        func size(_ text: String) -> CGSize { CGSize(width: CGFloat(text.count) * 4.8, height: 12) }
        let top = size(String(format: "%.0f", scale.upperBound)), low = size(String(format: "%.0f", scale.lowerBound))
        let corners = [
            CGRect(x: 4, y: layout.tempoRect.minY + 2, width: top.width, height: top.height),
            CGRect(x: 4, y: layout.tempoRect.maxY - 2 - low.height, width: low.width, height: low.height),
        ]
        let listed = tempoPoints(snapshot, layout)
        let points = listed.map {
            TempoLabels.Point(x: $0.x, y: tempoY($0.bpm, scale: scale, layout: layout), size: size(String(format: "%.2f", $0.bpm)))
        }
        let slots = TempoLabels.place(points, in: layout.tempoRect, blocked: corners)
        return zip(zip(listed, points), slots).compactMap { item, slot in
            slot == .hidden ? nil : (item.0.clip, TempoLabels.rect(slot, for: item.1))
        }
    }

    // MARK: - Tempo

    /// The tempo range the lane shows: what plays in view, the visible
    /// clips' targets, and at least ±2 BPM so a flat mix is not a line
    /// glued to an edge.
    static func tempoScale(_ snapshot: TimelineSnapshot, _ layout: TimelineLayout) -> ClosedRange<Double> {
        var low = Double.infinity
        var high = -Double.infinity
        var x: CGFloat = 0
        while x <= layout.size.width {
            let bpm = snapshot.tempo.bpm(atBeat: max(0, layout.beat(x)))
            low = min(low, bpm)
            high = max(high, bpm)
            x += 6
        }
        for clip in snapshot.clips {
            let px = layout.x(Double(clip.tempoAnchorBeat))
            guard px > -20, px < layout.size.width + 20 else { continue }
            let bpm = snapshot.master ?? clip.targetBPM ?? clip.sourceBPM
            low = min(low, bpm)
            high = max(high, bpm)
        }
        if !low.isFinite { low = 120; high = 120 }
        let middle = (low + high) / 2
        let half = max(high - low, 4) / 2 + 1
        // While a point is dragged the lane keeps the range it had, growing
        // only where the point goes past it - so the point moves under the
        // hand instead of the lane re-centring on it.
        if let hold = snapshot.tempoHold {
            return min(hold.lowerBound, low - 1)...max(hold.upperBound, high + 1)
        }
        return (middle - half)...(middle + half)
    }

    static func tempoY(_ bpm: Double, scale: ClosedRange<Double>, layout: TimelineLayout) -> CGFloat {
        let rect = layout.tempoRect.insetBy(dx: 0, dy: min(10, layout.tempoRect.height * 0.2))
        let unit = (bpm - scale.lowerBound) / (scale.upperBound - scale.lowerBound)
        return rect.maxY - CGFloat(unit) * rect.height
    }

    private static func tempoLane(_ context: inout GraphicsContext, _ size: CGSize,
                                  _ snapshot: TimelineSnapshot, _ layout: TimelineLayout) {
        let scale = tempoScale(snapshot, layout)
        let bottom = layout.tempoRect.maxY
        var line = Path()
        var x: CGFloat = 0
        while x <= size.width + 2 {
            let y = tempoY(snapshot.tempo.bpm(atBeat: max(0, layout.beat(x))), scale: scale, layout: layout)
            if x == 0 { line.move(to: CGPoint(x: x, y: y)) } else { line.addLine(to: CGPoint(x: x, y: y)) }
            x += 2
        }
        var area = line
        area.addLine(to: CGPoint(x: size.width + 2, y: bottom))
        area.addLine(to: CGPoint(x: 0, y: bottom))
        area.closeSubpath()
        context.fill(area, with: .color(snapshot.accent.opacity(0.08)))
        context.stroke(line, with: .color(snapshot.accent.opacity(0.9)), lineWidth: 1.4)

        // Ramp starts first, under the points: a diamond on the line where the
        // climb to a clip's tempo point begins, in the clip's lane colour.
        // None under a locked master: nothing climbs.
        for clip in snapshot.clips where snapshot.master == nil {
            guard let start = clip.rampStartBeat else { continue }
            let sx = layout.x(Double(start))
            guard sx > -8, sx < size.width + 8 else { continue }
            let sy = tempoY(snapshot.tempo.bpm(atBeat: Double(start)), scale: scale, layout: layout)
            var diamond = Path()
            diamond.move(to: CGPoint(x: sx, y: sy - 5))
            diamond.addLine(to: CGPoint(x: sx + 5, y: sy))
            diamond.addLine(to: CGPoint(x: sx, y: sy + 5))
            diamond.addLine(to: CGPoint(x: sx - 5, y: sy))
            diamond.closeSubpath()
            context.fill(diamond, with: .color(AppTheme.ground))
            context.stroke(diamond, with: .color(snapshot.laneColors[clip.lane]), lineWidth: clip.selected ? 2.2 : 1.4)
        }

        // Folded to a strip there is no room for numbers: the curve and its
        // points stay, and the header says the tempo.
        let labelled = layout.tempoRect.height >= 60
        // The scale first: its two numbers are in the corners, and the
        // point labels keep clear of them.
        let top = context.resolve(Text(String(format: "%.0f", scale.upperBound)).font(.system(size: 9)).foregroundStyle(.tertiary))
        let low = context.resolve(Text(String(format: "%.0f", scale.lowerBound)).font(.system(size: 9)).foregroundStyle(.tertiary))
        let topSize = top.measure(in: size)
        let lowSize = low.measure(in: size)
        if labelled {
            context.draw(top, at: CGPoint(x: 4, y: layout.tempoRect.minY + 2), anchor: .topLeading)
            context.draw(low, at: CGPoint(x: 4, y: layout.tempoRect.maxY - 2), anchor: .bottomLeading)
        }
        let corners = [
            CGRect(x: 4, y: layout.tempoRect.minY + 2, width: topSize.width, height: topSize.height),
            CGRect(x: 4, y: layout.tempoRect.maxY - 2 - lowSize.height, width: lowSize.width, height: lowSize.height),
        ]

        // The points: where the mix opens, then one per clip.
        var points: [(color: Color, hollow: Bool, selected: Bool, label: GraphicsContext.ResolvedText, point: TempoLabels.Point)] = []
        func label(_ bpm: Double) -> GraphicsContext.ResolvedText {
            context.resolve(Text(String(format: "%.2f", bpm)).font(.system(size: 9.5, weight: .medium)).monospacedDigit())
        }
        if let opening = snapshot.opening {
            let px = layout.x(0)
            if px > -12, px < size.width + 12 {
                let text = label(opening)
                points.append((snapshot.accent, false, false, text,
                               TempoLabels.Point(x: px, y: tempoY(opening, scale: scale, layout: layout), size: text.measure(in: size))))
            }
        }
        for clip in snapshot.clips {
            let px = layout.x(Double(clip.tempoAnchorBeat))
            guard px > -12, px < size.width + 12 else { continue }
            let bpm = snapshot.master ?? clip.targetBPM ?? clip.sourceBPM
            let text = label(bpm)
            let point = TempoLabels.Point(x: px, y: tempoY(bpm, scale: scale, layout: layout), size: text.measure(in: size))
            points.append((snapshot.laneColors[clip.lane], clip.targetBPM == nil && snapshot.master == nil, clip.selected, text, point))
        }
        let slots = TempoLabels.place(points.map(\.point), in: layout.tempoRect, blocked: corners)
        for (item, slot) in zip(points, slots) {
            let point = CGPoint(x: item.point.x, y: item.point.y)
            let color = item.color
            let dot = Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
            context.fill(dot, with: .color(item.hollow ? AppTheme.ground : color))
            context.stroke(dot, with: .color(color), lineWidth: item.selected ? 2.2 : 1.4)
            guard labelled, slot != .hidden else { continue }
            let rect = TempoLabels.rect(slot, for: item.point)
            context.draw(item.label, at: CGPoint(x: rect.minX, y: rect.midY), anchor: .leading)
        }
    }

    // MARK: - Clips

    private static func clip(_ context: inout GraphicsContext, _ clip: ClipDrawItem, _ laneColor: Color,
                             _ size: CGSize, _ layout: TimelineLayout) {
        let rect = layout.rect(for: clip.geometry, lane: clip.lane)
        guard rect.maxX > -4, rect.minX < size.width + 4, rect.width > 0.5 else { return }
        let color = clip.outOfRange ? Color.red : laneColor
        let shape = Path(roundedRect: rect, cornerRadius: 7)

        var inner = context
        inner.clip(to: shape)
        if clip.muted { inner.opacity = 0.35 }
        // Lit from above: a little more of the lane's colour at the top
        // than at the bottom, so a clip reads as a thing lying on the lane.
        inner.fill(shape, with: .linearGradient(Gradient(colors: [color.opacity(0.58), color.opacity(0.4)]),
                                                startPoint: CGPoint(x: rect.midX, y: rect.minY),
                                                endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
        // The clip's own row: the whole clip, or its top row when expanded.
        let own = layout.rowRect(clip.lane, part: nil)
        let top = rect.minY, bottom = clip.expanded ? own.maxY : rect.maxY
        // With sections shown and room for it, a strip of them under the
        // title, and the waveform under that.
        let strip = TimelineDrawing.sectionStrip(rowHeight: bottom - top, hasSections: !clip.sections.isEmpty)
        let waveRect = CGRect(x: rect.minX, y: top + 17 + strip, width: rect.width,
                              height: max(8, bottom - top - 21 - strip))
        let sectioned = !clip.sections.isEmpty
        if sectioned {
            // A dark panel under the clip's own row, whatever the lane's
            // colour and the window's appearance: the sections' colours
            // are made for it. The title keeps the lane's colour.
            inner.fill(Path(CGRect(x: rect.minX, y: top + 17, width: rect.width, height: bottom - top - 17)),
                       with: .color(sectionPanel))
            sections(&inner, clip, CGRect(x: rect.minX, y: top + 17, width: rect.width, height: strip),
                     waveRect, size, layout)
        } else {
            for segment in clip.segments {
                waveform(&inner, segment, clip.waveform, clip, waveRect, color, size, layout)
            }
        }
        if clip.expanded { stemRows(&inner, clip, rect, color, size, layout) }
        if clip.segments.count > 1 {
            var seams = Path()
            for segment in clip.segments.dropFirst() {
                let x = layout.x(segment.start)
                seams.move(to: CGPoint(x: x, y: rect.minY))
                seams.addLine(to: CGPoint(x: x, y: rect.maxY))
            }
            inner.stroke(seams, with: .color(color.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
        var title = clip.title
        // A gain makes the waveform taller or lower (see `waveform`), but
        // by how much it does not say; the title does.
        if clip.gainDB != 0 { title = String(format: "%+.0f dB · ", clip.gainDB) + title }
        // So is a key shift.
        if !clip.pitch.isNone { title = "Key \(clip.pitch.label) · " + title }
        // And stems played apart, which a folded lane does not show.
        if !clip.parts.isNeutral {
            if !clip.separated { title = "Stems · not separated · " + title } else if !clip.expanded { title = "Stems · " + title }
        }
        if clip.looping { title = "∞  " + title }
        if clip.muted { title = "Muted · " + title }
        // Not red alone: a lane can now be red itself, and the warning would
        // vanish into it.
        if clip.outOfRange { title = "⚠︎ " + title }
        // The name on a bar of its own: the lane's colour taken well down,
        // and the name in white on it - on the clip's own half-lit colour
        // it was grey on grey.
        let bar = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(TimelinePanel.titleHeight, rect.height))
        inner.fill(Path(bar), with: .color(color))
        inner.fill(Path(bar), with: .color(Color.black.opacity(0.58)))
        let label = clip.locked ? Text("\(Image(systemName: "lock.fill")) \(title)") : Text(title)
        inner.draw(label.font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white),
                   at: CGPoint(x: max(rect.minX, 0) + 6, y: rect.minY + 1.5), anchor: .topLeading)

        context.stroke(shape, with: .color(color.opacity(clip.selected ? 1 : 0.55)), lineWidth: clip.selected ? 2 : 1)
    }

    /// How tall the strip of sections under a clip's title is: none on a
    /// row too low to give it the room - there the sections are a tint and
    /// a hairline of colour only.
    static func sectionStrip(rowHeight: CGFloat, hasSections: Bool) -> CGFloat {
        hasSections && rowHeight >= 58 ? 13 : 0
    }

    /// What a clip with sections is drawn on.
    static let sectionPanel = Color(.sRGB, red: 0.055, green: 0.06, blue: 0.075).opacity(0.94)

    /// A section's colour, and the lighter one its name is written in.
    private static func sectionColors(_ kind: SectionKind) -> (fill: Color, type: Color) {
        guard let rgb = HexColor.components(kind.hex) else { return (.gray, .white) }
        func lift(_ c: Double) -> Double { c + (1 - c) * 0.42 }
        return (Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue),
                Color(.sRGB, red: lift(rgb.red), green: lift(rgb.green), blue: lift(rgb.blue)))
    }

    /// A clip's song's sections: each one's stretch of the waveform drawn
    /// in its colour on the dark panel, and in the strip above a tab of
    /// that colour with its name. A name stays in view while its section
    /// is: it is written from the window's edge when the section starts
    /// before it.
    private static func sections(_ context: inout GraphicsContext, _ clip: ClipDrawItem, _ strip: CGRect,
                                 _ wave: CGRect, _ size: CGSize, _ layout: TimelineLayout) {
        var lines = Path()
        for section in clip.sections {
            let x0 = max(layout.x(section.start), strip.minX), x1 = min(layout.x(section.end), strip.maxX)
            guard x1 > -4, x0 < size.width + 4, x1 - x0 > 0.5 else { continue }
            let colors = sectionColors(section.kind)
            let own = CGRect(x: x0, y: wave.minY, width: x1 - x0, height: wave.height)
            // A glow of the colour behind the waveform, strongest under
            // the strip.
            context.fill(Path(CGRect(x: x0, y: wave.minY - 2, width: x1 - x0, height: wave.height + 6)),
                         with: .linearGradient(Gradient(colors: [colors.fill.opacity(0.20), colors.fill.opacity(0.05)]),
                                               startPoint: CGPoint(x: 0, y: wave.minY), endPoint: CGPoint(x: 0, y: wave.maxY)))
            for segment in clip.segments {
                waveform(&context, segment, clip.waveform, clip, own, colors.fill, size, layout)
            }
            if strip.height > 0 {
                let tab = CGRect(x: x0 + 1, y: strip.minY + 1, width: max(1, x1 - x0 - 2), height: strip.height - 2)
                context.fill(Path(roundedRect: tab, cornerRadius: 3), with: .color(colors.fill.opacity(0.30)))
                context.fill(Path(roundedRect: CGRect(x: tab.minX, y: tab.minY, width: min(3, tab.width), height: tab.height),
                                  cornerRadius: 1.5), with: .color(colors.fill))
                let from = max(x0, 0) + 7
                let name = context.resolve(Text(section.kind.title).font(.system(size: 9, weight: .bold))
                    .foregroundStyle(colors.type))
                if x1 - from >= name.measure(in: CGSize(width: 400, height: 20)).width + 4 {
                    context.draw(name, at: CGPoint(x: from, y: tab.midY), anchor: .leading)
                }
            } else {
                context.fill(Path(CGRect(x: x0 + 0.5, y: wave.minY - 2, width: max(1, x1 - x0 - 1), height: 2.5)),
                             with: .color(colors.fill))
            }
            if section.index > 0 {
                lines.move(to: CGPoint(x: x0, y: wave.minY - 2))
                lines.addLine(to: CGPoint(x: x0, y: wave.maxY + 4))
            }
        }
        context.stroke(lines, with: .color(Color.white.opacity(0.16)), lineWidth: 1)
    }

    /// An expanded clip's stems, a row each under its own: the stem's
    /// waveform at the song's scale, its name and level, the row picked on
    /// it tinted - or, until the song is separated, how far that has got.
    private static func stemRows(_ context: inout GraphicsContext, _ clip: ClipDrawItem, _ rect: CGRect,
                                 _ color: Color, _ size: CGSize, _ layout: TimelineLayout) {
        var lines = Path()
        for stem in clip.stems {
            let row = layout.rowRect(clip.lane, part: stem)
            let box = CGRect(x: rect.minX, y: row.minY, width: rect.width, height: row.height)
            lines.move(to: CGPoint(x: rect.minX, y: row.minY))
            lines.addLine(to: CGPoint(x: rect.maxX, y: row.minY))
            let part = clip.parts[stem]
            if clip.selectedPart == stem {
                context.fill(Path(box), with: .color(color.opacity(0.18)))
            }
            var layer = context
            if part.muted { layer.opacity = 0.35 }
            if let waves = clip.stemWaveforms {
                let waveBox = box.insetBy(dx: 0, dy: 2)
                for segment in clip.segments {
                    waveform(&layer, segment, waves[stem.rawValue], clip, waveBox, color, size, layout)
                }
            }
            var label = stem.name.capitalized
            if part.muted { label += " · Muted" } else if part.gainDB != 0 { label += String(format: " · %+.0f dB", part.gainDB) }
            if box.height >= 14 {
                context.draw(Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary),
                             at: CGPoint(x: max(rect.minX, 0) + 6, y: box.minY + 1), anchor: .topLeading)
            }
        }
        context.stroke(lines, with: .color(color.opacity(0.35)), lineWidth: 0.5)
        guard clip.stemWaveforms == nil, let top = clip.stems.first, let bottom = clip.stems.last else { return }
        let first = layout.rowRect(clip.lane, part: top)
        let last = layout.rowRect(clip.lane, part: bottom)
        let note = clip.separating.map { "Separating into stems… \(Int($0 * 100)) %" }
            ?? (clip.separated ? "Loading the stems…" : "Click to separate into stems")
        context.draw(Text(note).font(.system(size: 10)).foregroundStyle(.secondary),
                     at: CGPoint(x: max(rect.minX, 0) + 60, y: (first.minY + last.maxY) / 2), anchor: .leading)
    }

    private static func waveform(_ context: inout GraphicsContext, _ segment: ClipSegment, _ waveform: Waveform?,
                                 _ clip: ClipDrawItem, _ rect: CGRect, _ color: Color, _ size: CGSize,
                                 _ layout: TimelineLayout) {
        // The clip's own gain is drawn: a track turned up stands taller,
        // one turned down lower, so two tracks trimmed to match look it.
        // (Not a loudness target's correction, which is worked out as the
        // mix plays, and not the volume line, which is drawn as a line.)
        let gain = Float(pow(10, clip.gainDB / 20))
        // A warped track: each stretch between two markers at its own tempo.
        guard let grid = clip.warped else {
            self.waveform(&context, segment, sourceBPM: clip.sourceBPM, waveform, rect, color, size, layout, gain: gain)
            return
        }
        for piece in grid.pieces(of: segment) {
            self.waveform(&context, ClipSegment(start: piece.start, end: piece.end, fileStart: piece.fileStart),
                          sourceBPM: piece.bpm, waveform, rect, color, size, layout, gain: gain)
        }
    }

    private static func waveform(_ context: inout GraphicsContext, _ segment: ClipSegment, sourceBPM: Double,
                                 _ waveform: Waveform?, _ rect: CGRect, _ color: Color, _ size: CGSize,
                                 _ layout: TimelineLayout, gain: Float = 1) {
        guard let waveform else { return }
        let framesPerBeat = 60 / sourceBPM * AudioFrames.sampleRate
        let framesPerPixel = framesPerBeat / layout.pixelsPerBeat
        var levelIndex = 0
        while levelIndex + 1 < waveform.levels.count,
              Double(waveform.framesPerBucket << (levelIndex + 1)) <= framesPerPixel {
            levelIndex += 1
        }
        let level = waveform.levels[levelIndex]
        let bucketFrames = Double(waveform.framesPerBucket << levelIndex)
        let x0 = max(layout.x(segment.start), 0, rect.minX)
        let x1 = min(layout.x(segment.end), size.width, rect.maxX)
        guard x1 > x0 else { return }
        let middle = rect.midY
        let half = rect.height / 2
        let count = level.count
        var peaks = Path()
        var body = Path()
        var px = x0.rounded(.down)
        while px < x1 {
            let f0 = (layout.beat(px) - segment.fileStart) * framesPerBeat
            let f1 = (layout.beat(px + 1) - segment.fileStart) * framesPerBeat
            let i0 = max(0, Int((f0 / bucketFrames).rounded(.down)))
            let i1 = min(count - 1, Int((f1 / bucketFrames).rounded(.down)))
            if i0 <= i1 {
                var high: Float = 0, low: Float = 0, rms: Float = 0
                for i in i0...i1 {
                    high = max(high, level.maxL[i], level.maxR[i])
                    low = min(low, level.minL[i], level.minR[i])
                    rms = max(rms, level.rmsL[i], level.rmsR[i])
                }
                if gain != 1 {
                    // Held to the row: a track pushed far up fills it.
                    high = min(high * gain, 1)
                    low = max(low * gain, -1)
                    rms = min(rms * gain, 1)
                }
                peaks.addRect(CGRect(x: px, y: middle - CGFloat(high) * half, width: 1,
                                     height: max(1, CGFloat(high - low) * half)))
                body.addRect(CGRect(x: px, y: middle - CGFloat(rms) * half, width: 1,
                                    height: max(1, CGFloat(2 * rms) * half)))
            }
            px += 1
        }
        context.fill(peaks, with: .color(color.opacity(0.45)))
        context.fill(body, with: .color(color.opacity(0.9)))
    }

    // MARK: - Automation

    private static func automation(_ context: inout GraphicsContext, _ size: CGSize,
                                   _ snapshot: TimelineSnapshot, _ layout: TimelineLayout) {
        for kind in AutomationKind.allCases {
            let active = snapshot.tool.kind == kind
            // With the clips showing the volume is on them all the same: a
            // level is set and a fade drawn without going anywhere for it.
            guard active || (snapshot.tool == .clips && kind == .volume) else { continue }
            for clip in snapshot.clips {
                for part in clip.rows {
                    let drawn = clip.automation(part)
                    // Live, points and all: a stem's row is its level lane,
                    // and the clip's own row carries its volume line - the
                    // line and its dots, without the Volume lane's guide
                    // and bands, which would sit on the waveform of every
                    // clip. A lane folded to a strip has no room for dots:
                    // there only a drawn curve shows, faintly.
                    let onClips = snapshot.tool == .clips && kind == .volume
                    let live = active || (onClips && (part != nil || !layout.collapsed.contains(clip.lane)))
                    guard live || !drawn.nodes(kind).isEmpty
                            || drawn.gestures.contains(where: { $0.kind == kind }) else { continue }
                    clipAutomation(&context, clip, part: part, kind: kind, active: live,
                                   plain: !active && part == nil, size, snapshot, layout)
                }
            }
        }
        if let marquee = snapshot.marquee {
            context.fill(Path(marquee), with: .color(snapshot.accent.opacity(0.08)))
            context.stroke(Path(marquee), with: .color(snapshot.accent.opacity(0.9)),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
    }

    /// One clip's curve of one kind. Automation exists only inside clips, so
    /// everything here is cut to the clip: the curve, the guide and the bands
    /// to its width, the nodes to its visible span. What a trim hid stays
    /// stored, but it is neither heard nor shown.
    private static func clipAutomation(_ context: inout GraphicsContext, _ clip: ClipDrawItem, part: Stem?,
                                       kind: AutomationKind, active: Bool, plain: Bool = false, _ size: CGSize,
                                       _ snapshot: TimelineSnapshot, _ layout: TimelineLayout) {
        let lane = clip.lane
        let rect = layout.rect(for: clip.geometry, lane: lane)
        let x0 = max(rect.minX, 0)
        let x1 = min(rect.maxX, size.width)
        guard x1 > x0 else { return }
        let anchor = clip.origin
        let span = clip.geometry.start...clip.geometry.end
        let color = snapshot.laneColors[lane]
        let curve = part.map { snapshot.partCurves[lane][$0.rawValue].curve(kind) } ?? snapshot.curves[lane].curve(kind)
        let drawn = clip.automation(part)
        let picked = snapshot.selection?.part == part ? snapshot.selection : nil
        func y(_ value: Double) -> CGFloat { layout.y(value: value, kind: kind, lane: lane, part: part) }
        let laneRect = layout.rowRect(lane, part: part)
        // The full row height, so a curve at +12 dB or silence is not cut
        // off at the clip's inset.
        var inner = context
        inner.clip(to: Path(CGRect(x: x0, y: laneRect.minY, width: x1 - x0, height: laneRect.height)))

        if active, !plain {
            // A stem's volume rests where the clip's does: the curve is a
            // change on top of its level, and at rest it is none.
            let rest = y(kind == .volume && part == nil ? 0 : kind.restValue)
            var guide = Path()
            guide.move(to: CGPoint(x: x0, y: rest))
            guide.addLine(to: CGPoint(x: x1, y: rest))
            inner.stroke(guide, with: .color(Color.primary.opacity(0.15)), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
            let bandTop = laneRect.minY + (part == nil ? 3 : 1)
            let bandHeight = laneRect.height - (part == nil ? 6 : 2)
            func band(_ gesture: AutomationGesture) -> Path? {
                let start = max(gesture.start + anchor, span.lowerBound)
                let end = min(gesture.end + anchor, span.upperBound)
                guard end > start else { return nil }
                return Path(roundedRect: CGRect(x: layout.x(start), y: bandTop,
                                                width: CGFloat((end - start) * layout.pixelsPerBeat), height: bandHeight),
                            cornerRadius: 3)
            }
            for gesture in drawn.gestures where gesture.kind == kind {
                guard let shape = band(gesture) else { continue }
                let chosen = picked?.contains(gesture: gesture.id, clip: clip.id) == true
                inner.fill(shape, with: .color(chosen ? snapshot.accent.opacity(0.22) : Color.primary.opacity(0.07)))
            }
            if let draft = snapshot.draft, draft.clip == clip.id, draft.part == part, draft.gesture.kind == kind,
               let shape = band(draft.gesture) {
                inner.fill(shape, with: .color(snapshot.accent.opacity(0.14)))
            }
        }

        // The lane curve holds this clip's curve over its span; the last
        // sample is taken just inside the end, where the lane already rests.
        var path = Path()
        var x = x0
        while true {
            let beat = min(layout.beat(x), span.upperBound - 1e-9)
            let point = CGPoint(x: x, y: y(curve.value(at: beat)))
            if x == x0 { path.move(to: point) } else { path.addLine(to: point) }
            if x >= x1 { break }
            x = min(x + 2, x1)
        }
        inner.stroke(path, with: .color(active ? Color.primary.opacity(plain ? 0.7 : 0.85) : color.opacity(0.55)),
                     lineWidth: active ? (plain ? 1.3 : 1.6) : 1)

        guard active else { return }
        let radius: CGFloat = part == nil ? (plain ? 3.5 : 4) : 3
        for node in drawn.nodes(kind) where span.contains(node.beat + anchor) {
            let point = CGPoint(x: layout.x(node.beat + anchor), y: y(node.value))
            guard point.x > -6, point.x < size.width + 6 else { continue }
            let dot = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius))
            context.fill(dot, with: .color(color))
            context.stroke(dot, with: .color(Color.white.opacity(0.9)), lineWidth: 1)
            if picked?.contains(node, clip: clip.id) == true {
                let ring = Path(ellipseIn: CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14))
                context.stroke(ring, with: .color(snapshot.accent), lineWidth: 2)
            }
            // The point under the hand: its value in a tag beside it, so a
            // drag is read as it is made - louder or quieter and by how
            // much, or where the filter cuts. To the right of the point and
            // above it, clear of the pointer; to the left near the right
            // edge, and below near the top, so it is never cut off.
            if let readout = snapshot.readout, readout.clip == clip.id, readout.part == part, readout.kind == kind,
               readout.node == node {
                // Under Stem Focus a stem pushed up is not louder: what moves
                // is the others, so that is what the tag says.
                let push = node.value - AutomationKind.volume.restValue
                let focusing = snapshot.stemFocus && kind == .volume && part != nil && push > StemFocus.threshold
                let words = focusing ? StemFocus.othersLabel(push: push)
                                     : kind.readout(node.value, onStem: part != nil)
                let text = Text(words)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                let label = context.resolve(text)
                let textSize = label.measure(in: CGSize(width: 200, height: 40))
                let tag = nodeTag(at: point, textSize: textSize, in: size)
                context.fill(Path(roundedRect: tag, cornerRadius: 4), with: .color(Color.black.opacity(0.82)))
                context.stroke(Path(roundedRect: tag, cornerRadius: 4), with: .color(snapshot.accent), lineWidth: 1)
                context.draw(label, at: CGPoint(x: tag.midX, y: tag.midY), anchor: .center)
            }
        }
    }
}
