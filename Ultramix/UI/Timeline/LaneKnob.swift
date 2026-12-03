//
//  LaneKnob.swift
//  Ultramix
//
//  One lane knob in the lane header: an unfilled track over 270°, the accent
//  arc over the part in use, a body disc with the raw value in the middle, and
//  the gap at the bottom so the two ends can be told apart. Pan fills from the
//  middle out.
//
//  The number is set like the lane's name beside it (callout, not bold, one
//  size for every value); the function under the knob like the transport bar's
//  captions (caption2). The knob is 38 points and the disc inside the arc 26,
//  so "127" - 22.7 points in that font - has room either side.
//
//  Drag up or down to turn it, double-click for neutral; a click shows its
//  curves on the timeline and a second click puts them away. The right-click
//  menu has the function and Learn, as Settings › MIDI Controller does.
//

import SwiftUI

struct LaneKnob: View {
    let slot: Int
    /// Picked in the lane headers: lit, and its lane of curves is the one
    /// the timeline shows.
    var selected = false
    /// A click on the knob (true), or the start of a turn (false): told
    /// what the knob is and where it stands.
    var onPick: (KnobState, Bool) -> Void = { _, _ in }
    var knobs = LaneKnobController.shared
    @Environment(\.accent) private var accent
    @State private var dragStart: Int?
    /// When the knob was last turned: the click that a short turn also
    /// counts as is not a second decision about its curves.
    @State private var lastTurn = Date.distantPast

    static let size: CGFloat = 38
    /// The lane name's size without its weight, the same for every value:
    /// 12 and 127 must not be drawn in two sizes.
    static let valueFont = Font.callout.monospacedDigit()

    private var state: KnobState { knobs.state(slot) }
    private var learning: Bool { knobs.learning == slot }
    private var lane: Int { slot / LaneKnobMath.knobsPerLane }
    private var number: Int { slot % LaneKnobMath.knobsPerLane + 1 }

    var body: some View {
        // Read here, in the body, and handed to the Canvas, so the value is
        // what the view observes - not something only its drawing closure
        // happens to read (see TimelineView's children, which froze that way).
        let current = state
        let learning = learning
        let selected = selected
        VStack(spacing: -1) {
            Canvas { context, size in draw(current, learning: learning, selected: selected, in: &context, size: size) }
                .frame(width: Self.size, height: Self.size)
            Text(current.function.short)
                .font(.caption2.weight(selected ? .semibold : .regular))
                .foregroundStyle(learning || selected ? accent : .secondary)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(width: Self.size + 2)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    if dragStart == nil { onPick(state, false) }
                    let start = dragStart ?? state.value
                    dragStart = start
                    lastTurn = Date()
                    // Two points a step: the full travel is a comfortable
                    // 254-point drag, and one step is still reachable.
                    knobs.set(slot, to: start - Int((drag.translation.height / 2).rounded()))
                }
                .onEnded { _ in
                    dragStart = nil
                    lastTurn = Date()
                }
        )
        .onTapGesture(count: 2) { knobs.reset(slot) }
        .simultaneousGesture(TapGesture().onEnded {
            guard Date().timeIntervalSince(lastTurn) > 0.3 else { return }
            onPick(state, true)
        })
        .contextMenu {
            Picker("Function", selection: Binding(get: { state.function },
                                                  set: { knobs.setFunction(slot, $0) })) {
                ForEach(KnobFunction.allCases) { Text($0.title).tag($0) }
            }
            Button(learning ? "Cancel Learn" : "Learn") { knobs.toggleLearn(slot) }
            Button("Forget CC") { knobs.forget(slot) }
                .disabled(!knobs.setup.slots[slot].isAssigned)
            Divider()
            Button("Reset") { knobs.reset(slot) }
        }
        .help(help)
        // A slider to Accessibility: a plain element with an adjustable
        // action came out as an unlabelled AXUnknown.
        .accessibilityRepresentation {
            Slider(value: Binding(get: { Double(state.value) }, set: { knobs.set(slot, to: Int($0.rounded())) }),
                   in: 0...127, step: 1) {
                Text("Lane \(LaneStyle.number(lane)) knob \(number), \(state.function.title)")
            }
        }
    }

    private var help: String {
        let assignment = knobs.setup.slots[slot]
        let source = learning ? "Learn: move a control on the MIDI controller" : assignment.label
        let what = switch state.function {
        case .filter: "One filter knob: out in the middle, turn it down for a low-pass, up for a high-pass."
        case .volume: "The lane's level while you listen, on top of the volume line drawn on its tracks."
        default: state.function.title + "."
        }
        return "Lane \(LaneStyle.number(lane)) · \(what) Drag up or down to turn it, double-click to put it back. Click to show its curves on the tracks, click again to put them away. Right-click to change what it does. MIDI: \(source)."
    }

    /// What the knob reads. The one-knob filter counts from its middle -
    /// 0 is out, below it the low-pass, above it the high-pass - so its
    /// rest is not a bare 64; every other knob shows its value as it is.
    static func reading(_ state: KnobState) -> String {
        guard state.function == .filter else { return "\(state.value)" }
        let offset = state.value - 64
        return offset > 0 ? "+\(offset)" : "\(offset)"
    }

    private func draw(_ state: KnobState, learning: Bool, selected: Bool, in context: inout GraphicsContext, size: CGSize) {
        let margin: CGFloat = 1.5
        let arcWidth: CGFloat = 3
        let diameter = min(size.width, size.height) - margin * 2
        guard diameter > 0 else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = diameter / 2 - arcWidth / 2
        let fraction = CGFloat(state.value) / 127

        // Degrees clockwise from 3 o'clock, y down: 135 → 405 sweeps from
        // lower left over the top to lower right, the gap at 6 o'clock.
        let trackStart = 135.0
        let trackSweep = 270.0
        context.stroke(arc(center, radius, trackStart, trackStart + trackSweep),
                       with: .color(learning ? accent.opacity(0.5) : .secondary.opacity(0.25)),
                       style: StrokeStyle(lineWidth: arcWidth, lineCap: .round))

        // Pan fills from the middle toward the value; at 64 exactly the span
        // is empty and nothing is drawn.
        let bipolar = state.function.bipolar
        let middle = trackStart + trackSweep * 64 / 127
        let fillStart = bipolar ? middle : trackStart
        let fillEnd = trackStart + trackSweep * fraction
        if abs(fillEnd - fillStart) > 0.01 {
            // Light grey, not the accent: three lanes of lit rings drowned
            // out the playhead. The accent is kept for MIDI Learn.
            context.stroke(arc(center, radius, fillStart, fillEnd),
                           with: .color(learning ? accent : Color.primary.opacity(0.75)),
                           style: StrokeStyle(lineWidth: arcWidth, lineCap: .round))
        }

        let bodyRadius = radius - arcWidth
        guard bodyRadius > 0 else { return }
        let face = Path(ellipseIn: CGRect(x: center.x - bodyRadius, y: center.y - bodyRadius,
                                          width: bodyRadius * 2, height: bodyRadius * 2))
        context.fill(face, with: .color(AppTheme.raised))
        context.stroke(face, with: .color(selected ? accent : .secondary.opacity(0.35)), lineWidth: selected ? 1.5 : 1)

        // Always the same size - the knob is big enough for "127" - so the
        // number does not jump when it goes from two digits to three.
        context.draw(context.resolve(Text(Self.reading(state))
                        .font(Self.valueFont)), at: center)
    }

    /// A polyline rather than `Path.addArc`, so the sweep direction does not
    /// depend on that API's clockwise flag in a flipped space.
    private func arc(_ center: CGPoint, _ radius: CGFloat, _ start: Double, _ end: Double) -> Path {
        var path = Path()
        let steps = 36
        for step in 0...steps {
            let degrees = start + (end - start) * Double(step) / Double(steps)
            let radians = degrees * .pi / 180
            let point = CGPoint(x: center.x + radius * cos(radians), y: center.y + radius * sin(radians))
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

/// A lane's stem knob, under its two: the level of one stem - drums, bass,
/// vocals or the rest - for every clip on the lane, in whole dB. Smaller
/// than the lane's own knobs, so four sit in a row; 0 dB is straight up
/// and the arc fills from there, down to the left and up to the right.
///
/// Drag up or down to turn it, double-click for 0 dB. A click picks it,
/// which shows the stem's row under the lane's clips.
struct StemKnob: View {
    let lane: Int
    let stem: Stem
    let dB: Double
    let selected: Bool
    /// Stem Focus is on: above 0 dB the knob lowers the other stems.
    let focus: Bool
    let onPick: () -> Void
    let onBegin: () -> Void
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    @Environment(\.accent) private var accent
    @State private var dragStart: Double?

    static let size: CGFloat = 32

    var body: some View {
        let dB = dB, selected = selected
        VStack(spacing: -1) {
            Canvas { context, size in draw(dB, selected: selected, in: &context, size: size) }
                .frame(width: Self.size, height: Self.size)
            Text(StemKnobMath.short(stem))
                .font(.caption2.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? accent : .secondary)
        }
        .frame(width: Self.size + 2)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    if dragStart == nil {
                        onPick()
                        onBegin()
                    }
                    let start = dragStart ?? dB
                    dragStart = start
                    // Three points a dB: the whole travel is a 108-point drag.
                    onChange(start - (drag.translation.height / 3).rounded())
                }
                .onEnded { _ in
                    dragStart = nil
                    onEnd()
                }
        )
        .onTapGesture(count: 2) {
            guard dB != 0 else { return }
            onBegin()
            onChange(0)
            onEnd()
        }
        .simultaneousGesture(TapGesture().onEnded { onPick() })
        .help(help)
        .accessibilityRepresentation {
            Slider(value: Binding(get: { dB }, set: { value in
                onBegin()
                onChange(value.rounded())
                onEnd()
            }), in: Clip.gainRange, step: 1) {
                Text("Lane \(LaneStyle.number(lane)) \(stem.name) level")
            }
        }
    }

    private var help: String {
        let level = "Lane \(LaneStyle.number(lane)) · \(stem.name.capitalized) level · \(StemKnobMath.label(dB: dB)) dB, on every clip of the lane."
        let how = " Drag up or down, double-click for 0 dB. Click to show the \(stem.name) row on the timeline."
        return level + how + (focus ? " With Focus on, above 0 dB it stays at its level and lowers the other stems." : "")
    }

    private func draw(_ dB: Double, selected: Bool, in context: inout GraphicsContext, size: CGSize) {
        let arcWidth: CGFloat = 2.5
        let diameter = min(size.width, size.height) - 3
        guard diameter > 0 else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = diameter / 2 - arcWidth / 2
        let trackStart = 135.0, trackSweep = 270.0
        context.stroke(arc(center, radius, trackStart, trackStart + trackSweep),
                       with: .color(.secondary.opacity(0.25)), style: StrokeStyle(lineWidth: arcWidth, lineCap: .round))
        let middle = trackStart + trackSweep / 2
        let end = trackStart + trackSweep * StemKnobMath.fraction(dB: dB)
        if abs(end - middle) > 0.01 {
            // A push up in the accent: with Focus on it is what takes the
            // other stems down.
            context.stroke(arc(center, radius, middle, end),
                           with: .color(dB > 0 ? accent : Color.primary.opacity(0.75)),
                           style: StrokeStyle(lineWidth: arcWidth, lineCap: .round))
        }
        let bodyRadius = radius - arcWidth
        guard bodyRadius > 0 else { return }
        let face = Path(ellipseIn: CGRect(x: center.x - bodyRadius, y: center.y - bodyRadius,
                                          width: bodyRadius * 2, height: bodyRadius * 2))
        context.fill(face, with: .color(AppTheme.raised))
        context.stroke(face, with: .color(selected ? accent : .secondary.opacity(0.35)), lineWidth: selected ? 1.5 : 1)
        context.draw(context.resolve(Text(StemKnobMath.label(dB: dB)).font(.caption2.monospacedDigit())), at: center)
    }

    private func arc(_ center: CGPoint, _ radius: CGFloat, _ start: Double, _ end: Double) -> Path {
        var path = Path()
        let steps = 24
        for step in 0...steps {
            let radians = (start + (end - start) * Double(step) / Double(steps)) * .pi / 180
            let point = CGPoint(x: center.x + radius * cos(radians), y: center.y + radius * sin(radians))
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
