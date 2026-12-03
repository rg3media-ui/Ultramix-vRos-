//
//  TimelineBar.swift
//  Ultramix
//
//  The strip right above the ruler: how the curves showing are drawn, which
//  stems have a row, how a dragged clip moves, whether the view follows the
//  playhead, and zoom. All of it is about the timeline below, so it sits there
//  and not in the window's toolbar, where it read like a switch for the whole
//  window. Which curves show - volume, pan, a filter - is picked in the side
//  pane beside the lanes (LaneHeaders), not here.
//

import SwiftUI

struct TimelineBar: View {
    let session: MixSession
    @Binding var pixelsPerBeat: Double
    @Binding var follow: Bool
    @Binding var tool: TimelineTool
    @Binding var drawStyle: DrawStyle
    @Binding var period: Double

    static let height: CGFloat = 36

    /// Full words where there is room; where the column is narrow - library
    /// and inspector both open - "Move" goes, Follow Playhead becomes its
    /// symbol and the zoom slider shorter, rather than every label being cut.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(compact: false)
            row(compact: true)
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.height)
        .barSurface()
    }

    private func row(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 12) {
            // Only while a lane of curves is up (the side pane's Show
            // switches): what it is, how a drag draws on it, and the way
            // back to the clips.
            if tool != .clips {
                Text(compact ? tool.title : "Drawing \(tool.title)")
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Picker("Draw", selection: $drawStyle) {
                    ForEach(DrawStyle.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .help("Nodes: click to place a point, drag across empty space to select points. Step, sine, triangle: drag to draw a repeating movement, ⇧-drag to select. Delete removes the selection; ⌥-click removes a single point; double-click resets a point to its resting value.")
                if drawStyle != .nodes {
                    Picker("Period", selection: $period) {
                        ForEach([0.25, 0.5, 1.0, 2.0, 4.0, 8.0], id: \.self) { value in
                            Text(Self.periodTitle(value)).tag(value)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("Length of one cycle of the movement")
                }
                Button("Done") { tool = .clips }
                    .tip("Put the \(tool.title) curves away and go back to moving and cutting tracks (A).", session)

                Divider().frame(height: 16)
            }

            // Which stems have a row under the clips. Beside the tools on
            // purpose: the tool says what is drawn - volume, a filter - and
            // these say on what, so "high-pass on the drums" is two clicks
            // side by side.
            HStack(spacing: 2) {
                if !compact {
                    Text("Stems").foregroundStyle(.secondary).fixedSize().padding(.trailing, 4)
                }
                ForEach(Stem.allCases, id: \.self) { stem in
                    Toggle(isOn: Binding(get: { session.isStemShown(stem) },
                                         set: { _ in session.toggleShownStem(stem) })) {
                        Text(compact ? String(stem.name.prefix(1)).uppercased() : stem.name.capitalized).fixedSize()
                    }
                    .toggleStyle(.button)
                    .tip("Show or hide the \(stem.name) row under every track. In it, click to add a dot on the \(stem.name) level and drag it up or down. With LPF, HPF or Pan showing (the Show switches beside the lanes), you draw that on the \(stem.name) alone.", session)
                    .accessibilityLabel("\(stem.name.capitalized) rows")
                }
                Toggle(isOn: Binding(get: { session.stemFocus }, set: { session.stemFocus = $0 })) {
                    Text(compact ? "F" : "Focus").fixedSize()
                }
                .toggleStyle(.button)
                .padding(.leading, 4)
                .tip("Stem Focus (like Virtual DJ EZ Remix): push a stem above 0 dB and it stays at its own level while the others go down - 4 dB for every dB, muted at a full +12 push. Push vocals and drums up and only bass and other drop. Pushing a stem down only lowers that stem.", session)
                .accessibilityLabel("Stem Focus")
            }

            Toggle(isOn: Binding(get: { session.showSections }, set: { session.showSections = $0 })) {
                Text(compact ? "§" : "Sections").fixedSize()
            }
            .toggleStyle(.button)
            .tip("Show each song's sections on its track - intro, verse, chorus, drop, breakdown, outro - coloured and named. They are a first guess: right-click a section to rename it, split it, join it to the one before, or select it to cut, copy or delete. Songs are listened to once in the background to tell verse from chorus.", session)
            .accessibilityLabel("Song sections")

            Divider().frame(height: 16)

            // For every clip, so it shows whatever is selected: the grid a
            // dragged clip lands on. Off does not let a clip be dragged.
            HStack(spacing: 6) {
                if !compact {
                    Text("Grid").foregroundStyle(.secondary).fixedSize()
                }
                Picker("Grid", selection: Binding(get: { session.moveMode }, set: { session.moveMode = $0 })) {
                    ForEach(MoveMode.allCases.filter { $0 != .off }) { Text($0.title).tag($0) }
                    Divider()
                    Text("Off - Tracks Stay Put").tag(MoveMode.off)
                }
                .labelsHidden()
                .fixedSize()
            }
            .tip("What a dragged track lands on: Bar, Half Bar, Beat, 1/8 (half a beat), 1/16 (a quarter beat), or Free - exactly where you let go. Hold ⌘ while dragging to move freely for that one drag; G switches between Free and the grid you had. ⌥← ⌥→ move the selected tracks a beat, or a step of 1/8 or 1/16.", session)

            Toggle(isOn: Binding(get: { session.autoMix }, set: { session.autoMix = $0 })) {
                Text(compact ? "Auto" : "Auto Mix").fixedSize()
            }
            .toggleStyle(.button)
            .tip("Auto Mix on: drop a track over another and it snaps to where its mix begins, the mix is written there at once, and follows the track when you move it. The menu beside it picks the style and length.", session)
            .accessibilityLabel("Auto Mix")
            autoMixMenu(compact: compact)

            Spacer(minLength: 8)

            Toggle(isOn: $follow) {
                if compact {
                    Image(systemName: "arrow.right.to.line")
                } else {
                    Text("Follow Playhead").fixedSize()
                }
            }
            .toggleStyle(.button)
            .tip("Follow Playhead: keep the playhead in view while the mix plays.", session)
            .accessibilityLabel("Follow Playhead")

            HStack(spacing: 4) {
                Button { pixelsPerBeat = TimelineZoom.zoomed(pixelsPerBeat, by: 1 / 1.5) } label: {
                    Image(systemName: "minus")
                }
                .accessibilityLabel("Zoom out")
                Slider(value: Binding(get: { log2(pixelsPerBeat) },
                                      set: { pixelsPerBeat = pow(2, $0) }),
                       in: log2(TimelineZoom.range.lowerBound)...log2(TimelineZoom.range.upperBound))
                    .frame(width: compact ? 64 : 100)
                    .accessibilityLabel("Zoom")
                Button { pixelsPerBeat = TimelineZoom.zoomed(pixelsPerBeat, by: 1.5) } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Zoom in")
            }
            .buttonStyle(.borderless)
            .tip("Zoom: + and −, the mouse wheel, or pinch. Z zooms to the selection, X out to the whole mix.", session)
        }
    }

    /// The Auto Mix dropdown. With part of a track selected it leads with
    /// mixing that part: pick a style and it is written at once - at the
    /// track's ending, at the length chosen below it, unless told to keep to
    /// the selection. With a whole track selected it leads with mixing that
    /// track's ending, one click. Under that, what a dropped track gets.
    @ViewBuilder
    private func autoMixMenu(compact: Bool) -> some View {
        let selected = session.activeRanges
        let beats = selected.last.map { Int($0.length) } ?? 0
        let tracks = session.selection.count
        Menu {
            if !selected.isEmpty {
                Section(selected.count > 1 ? "Mix the Selected Parts - click a style to apply"
                                           : "Mix the Selected Part (\(beats) beats) - click a style to apply") {
                    ForEach(TransitionStyle.allCases) { style in
                        Button(style.title) {
                            session.transitionStyle = style
                            session.applyTransitionToRanges()
                        }
                    }
                }
                Section("Length") {
                    ForEach([0] + AutoMix.lengths.filter { $0 > 0 }, id: \.self) { length in
                        Toggle(length == 0 ? "As Selected" : "\(length) Beats", isOn: Binding(
                            get: { session.selectionMixBeats == length },
                            set: { if $0 { session.selectionMixBeats = length } }))
                    }
                }
                Section("Where a Length Goes") {
                    Toggle("At the End of the Track", isOn: Binding(
                        get: { session.selectionMixAtEnd }, set: { if $0 { session.selectionMixAtEnd = true } }))
                    Toggle("From the Selection's Start", isOn: Binding(
                        get: { !session.selectionMixAtEnd }, set: { if $0 { session.selectionMixAtEnd = false } }))
                }
                .disabled(session.selectionMixBeats == 0)
                Divider()
            } else if tracks > 0 {
                Section("Mix the Selected \(tracks == 1 ? "Track's Ending" : "Tracks' Endings") (\(AutoMix.lengthTitle(session.autoMixBeats))) - click a style") {
                    ForEach(TransitionStyle.allCases) { style in
                        Button(style.title) { session.mixSelectedEndings(style) }
                    }
                }
                Divider()
            }
            Section("When a Track Is Dropped - Length") {
                ForEach(AutoMix.lengths, id: \.self) { beats in
                    Toggle(AutoMix.lengthTitle(beats), isOn: Binding(
                        get: { session.autoMixBeats == beats }, set: { if $0 { session.autoMixBeats = beats } }))
                }
            }
            Section("When a Track Is Dropped - Style") {
                ForEach(TransitionStyle.allCases) { style in
                    Toggle(style.title, isOn: Binding(
                        get: { session.autoMixStyle == style }, set: { if $0 { session.autoMixStyle = style } }))
                }
            }
            Section("Vocals Out and Vocals + Drums Out") {
                Toggle("Soft Ending (Fade the Last Bars, No Hard Cut)", isOn: Binding(
                    get: { session.softEnding }, set: { session.softEnding = $0 }))
            }
            Section("When Several Tracks Are Dropped Together") {
                Toggle("Plan Each Mix (Length From Intro and Outro, Style to Fit the Pair)", isOn: Binding(
                    get: { session.smartMix }, set: { session.smartMix = $0 }))
                Toggle("Put Them in Order by Tempo and Key", isOn: Binding(
                    get: { session.arrangeDrop }, set: { session.arrangeDrop = $0 }))
                    .disabled(!session.smartMix)
            }
            Section("Tempo") {
                Toggle("Change Tempo Inside the Mix (Each Song Keeps Its Own)", isOn: Binding(
                    get: { session.tempoInMix }, set: { session.tempoInMix = $0 }))
            }
        } label: {
            if !selected.isEmpty {
                // Lit up while a part is selected: this is where it is mixed.
                Label(compact ? "Mix" : "Mix Selection", systemImage: "wand.and.stars")
                    .foregroundStyle(Color.accentColor)
                    .fontWeight(.semibold)
            } else {
                let length = AutoMix.lengthShort(session.autoMixBeats)
                Text(compact ? "" : "\(session.autoMixStyle.title)\(length.isEmpty ? "" : " · \(length)")")
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .tip(selected.isEmpty
             ? "The mix Auto Mix writes when you drop a track - its style and length. A dropped track snaps to where its mix begins; hold ⌥ to drop it exactly where you let go. Select a track and this menu mixes its ending in one click; select part of a track (drag across it) and it mixes that."
             : "Pick a style here and it is written at the ending of the track you selected part of, at the length chosen below - or exactly on the part, with As Selected. The selection stays, so you can try another style straight away.", session)
    }

    static func periodTitle(_ beats: Double) -> String {
        switch beats {
        case 0.25: "1/16"
        case 0.5: "1/8"
        case 1: "1 beat"
        case 2: "2 beats"
        case 4: "1 bar"
        default: "\(Int(beats / 4)) bars"
        }
    }
}

/// The line along the bottom of the window: how much there is in the mix on
/// the left, what is selected on the right.
struct StatusLine: View {
    let session: MixSession
    let library: Library
    @AppStorage(Tips.storageKey) private var showTips = true

    /// What to tell the user now: the tip for what is under the pointer, or
    /// - with part of a track selected - what to do with it.
    private var tip: String? {
        guard showTips else { return nil }
        if let hint = session.hint { return hint }
        let ranges = session.activeRanges
        guard let last = ranges.last else { return nil }
        let beats = Int(last.length)
        return ranges.count > 1
            ? "\(ranges.count) parts selected - open Mix Selection at the top and click a style to mix them: the earlier track goes out over its part, the other comes in over its own."
            : "\(beats) beats selected - Delete chops it out and closes the gap. Mix Selection at the top mixes it. Right-click to copy or cut the audio or the automation. ⇧-drag on another track to select its part too."
    }

    var body: some View {
        HStack(spacing: 12) {
            if let tip {
                Label(tip, systemImage: "lightbulb")
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text(summary)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            Text(selection)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 22)
        .barSurface()
    }

    private var summary: String {
        let clips = session.document.clips.count
        // A dropped song stays invisible until it is analysed; this says
        // that something is on its way.
        let waiting = session.awaitingPlacement.count
        let prefix = waiting == 0 ? "" : "Analysing \(waiting) song\(waiting == 1 ? "" : "s") for the mix · "
        guard clips > 0 else { return prefix + "No clips · drag tracks from the library onto a lane" }
        let seconds = max(0, session.tempo.seconds(atBeat: session.endBeat))
        return prefix + "\(clips) clip\(clips == 1 ? "" : "s") · \(Int(seconds) / 60):\(String(format: "%02d", Int(seconds) % 60))"
    }

    private var selection: String {
        if let ref = session.selectedMark {
            let grids = session.grids
            guard let mark = session.document.placedMarks(grids).first(where: { $0.ref == ref }),
                  let transition = session.document.transition(over: mark.start, mark.end, grids: grids)
            else { return "Transition selected" }
            return "\(mark.title) · Lane \(LaneStyle.number(transition.outgoingLane)) → Lane \(LaneStyle.number(transition.incomingLane))"
        }
        let count = session.selection.count
        guard count == 1, let id = session.selection.first,
              let clip = session.document.clips.first(where: { $0.id == id }) else {
            return count == 0 ? "Nothing selected" : "\(count) clips selected"
        }
        let lane = "Lane \(LaneStyle.number(clip.lane))"
        if let part = session.selectedPart { return "\(lane) · \(part.name.capitalized) of the clip selected" }
        return "\(lane) · \(library.track(clip.trackID)?.displayName ?? "clip") selected"
    }
}
