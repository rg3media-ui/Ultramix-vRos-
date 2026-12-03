//
//  MixSession.swift
//  Ultramix
//
//  The mix being edited: the document, its undo history, its file, and the
//  engine playing it.
//
//  Every change goes through `perform`, which works on a copy and commits the
//  whole change or none of it. On commit the old document goes on the undo
//  stack and a new render plan goes to the engine, so the next buffer already
//  plays the edit - editing while the mix runs needs nothing special.
//
//  A drag is one undo step: `beginGesture` records the document once, then the
//  pointer moves it with `perform(undoable: false)`.
//

import Foundation
import Observation
import AppKit

/// A request to open the beatgrid editor for a track.
struct BeatgridRequest: Identifiable {
    let id: UUID
    /// Opens the editor with the BPM correction panel already showing.
    var correctBPM = false
}

@Observable
final class MixSession {
    let library: Library
    let engine = PlaybackEngine()
    let preview = PreviewPlayer()
    /// A track asked to be auditioned whose audio is still being decoded.
    fileprivate(set) var pendingAudition: UUID?
    /// Auditioning, or about to: what keeps the library's arrow keys
    /// auditioning while the next track is decoded.
    var isAuditioning: Bool { preview.isPlaying || pendingAudition != nil }

    // View state that more than one view reaches for.
    /// Which editing tool the timeline is in. Here rather than in the view
    /// because adding a track has to bring it back to Clips.
    var tool: TimelineTool = .clips
    /// The transition ⇧⌘X and the Crossfade buttons apply: the one chosen
    /// last, remembered on this Mac.
    var transitionStyle: TransitionStyle = TransitionStyle(
        rawValue: UserDefaults.standard.string(forKey: "transitionStyle") ?? "") ?? .air {
        didSet { UserDefaults.standard.set(transitionStyle.rawValue, forKey: "transitionStyle") }
    }
    /// Auto Mix (AutoMix.swift): a record put over the end of another gets
    /// its transition at once, in the style above, and the transition
    /// follows the record when it is moved. Remembered on this Mac.
    var autoMix: Bool = AutoMix.isOn {
        didSet { AutoMix.isOn = autoMix }
    }
    /// The style a dropped track gets (AutoMix.style) - apart from
    /// `transitionStyle`, which a selected part, a bar and ⇧⌘X use.
    var autoMixStyle: TransitionStyle = AutoMix.style {
        didSet { AutoMix.style = autoMixStyle }
    }
    /// How long Auto Mix's transitions run: the whole overlap (0) or its
    /// last so many beats. Remembered on this Mac.
    var autoMixBeats: Int = AutoMix.maxBeats {
        didSet { AutoMix.maxBeats = autoMixBeats }
    }

    /// Soft Ending (AutoMix.softEnding): the styles that end in a hard cut
    /// fade over the last eighth of the mix instead. Remembered on this
    /// Mac; it is read when a mix is written, so what is already written
    /// keeps its ending until it is written again.
    var softEnding: Bool = AutoMix.softEnding {
        didSet { AutoMix.softEnding = softEnding }
    }

    /// Auto Mix plans a drop of several songs pair by pair (SmartMix.swift):
    /// how long each mix is, where it sits and in which style.
    var smartMix: Bool = SmartMix.plans {
        didSet { SmartMix.plans = smartMix }
    }
    /// A mix changes tempo inside itself: the outgoing song keeps its own
    /// until the mix begins (`MixDocument.setMixTempo`).
    var tempoInMix: Bool = SmartMix.tempoInMix {
        didSet { SmartMix.tempoInMix = tempoInMix }
    }
    /// A drop of several songs is put in order by tempo and key first.
    var arrangeDrop: Bool = SmartMix.arranges {
        didSet { SmartMix.arranges = arrangeDrop }
    }
    /// The mix's tempo is written with a mix: only in a mix - a live set
    /// steps its tempo where each song begins.
    private var mixTempo: Bool { tempoInMix && !isLive }

    /// A track's key, for the model - `KeyLookup`.
    var keyLookup: KeyLookup { { [library] in library.track($0)?.key?.key } }

    /// A track's sections, for the model - `SectionLookup`: the user's own
    /// or else what the analyser has read so far.
    var sectionLookup: SectionLookup { { [library] in library.sections(for: $0) } }

    /// Writes the transitions of clips just added, moved or trimmed again
    /// (`MixDocument.remix`); `before` is the mix as it was before the
    /// edit. Part of that edit's undo step. The mix only: a live set makes
    /// its own beatmixes.
    func remix(_ ids: Set<UUID>, from before: MixDocument) {
        guard autoMix, !isLive, !ids.isEmpty else { return }
        let style = autoMixStyle
        let beats = autoMixBeats
        let grids = grids
        let sections = sectionLookup
        let tempo = mixTempo
        perform(undoable: false, quiet: true) {
            $0.remix(ids, from: before, style: style, maxBeats: beats, sections: sections, tempoInMix: tempo, grids: grids)
        }
        // A stem style moves stems, so its songs are separated.
        if document.clips.contains(where: { $0.automation.transitions.contains { $0.style?.usesStems ?? false } }) {
            separateForStemSwitches()
        }
    }
    /// The beatmix the toolbar's Beatmix button adds with: the one chosen
    /// last, remembered on this Mac.
    var beatmixLength: BeatmixLength = BeatmixLength.current {
        didSet { BeatmixLength.current = beatmixLength }
    }

    /// What Return and a double-click in the library do; see LibraryAddMode.
    var libraryAddMode: LibraryAddMode = LibraryAddMode.current {
        didSet { LibraryAddMode.current = libraryAddMode }
    }
    /// What a dragged clip snaps to, or whether it moves at all:
    /// remembered on this Mac.
    var moveMode: MoveMode = MoveMode.current {
        didSet { MoveMode.current = moveMode }
    }
    var showBounce = false
    /// The track open in the beatgrid pane. A new request always shows the
    /// pane, even when it was hidden: asking for a beatgrid is asking to see it.
    var beatgridRequest: BeatgridRequest? {
        didSet { if beatgridRequest != nil { beatgridHidden = false } }
    }
    /// The pane folded down to a bar: still open on its track, with its
    /// mark and zoom, but out of the way of the timeline. E or a click on
    /// the bar brings it back.
    var beatgridHidden = false

    /// The track Edit Beatgrid (inspector, ⌘E) means: the selected clips'
    /// track, or the one selected in the library, whichever was picked last.
    /// The editor works on the library's track, never on a clip, so a track
    /// not yet in the mix is as editable as one that is.
    var beatgridTarget: UUID? {
        let tracks = Set(document.clips.filter { selection.contains($0.id) }.map(\.trackID))
        let fromClips = tracks.count == 1 ? tracks.first : nil
        let fromLibrary = library.selection.count == 1 ? library.selection.first : nil
        return lastPick == .library ? fromLibrary ?? fromClips : fromClips ?? fromLibrary
    }

    /// Edit Beatgrid (inspector, ⌘E): opens the target, or - when the pane
    /// already shows it - folds it away and back, as E does.
    func beatgridButton() {
        guard let target = beatgridTarget else { return }
        if beatgridRequest?.id == target {
            toggleBeatgrid()
        } else {
            beatgridRequest = BeatgridRequest(id: target)
        }
    }

    /// E: folds the beatgrid pane away, or brings it back; nothing while no
    /// track is open in it. A preview playing in the pane stops as it folds.
    func toggleBeatgrid() {
        guard beatgridRequest != nil else { return }
        if !beatgridHidden { preview.stop() }
        beatgridHidden.toggle()
    }
    /// When the output last clipped; the meter's overload lamp holds on it.
    @ObservationIgnored var lastOverload = Date.distantPast

    private(set) var document = MixDocument() {
        // Every change reaches the rows at once, whichever way it came: an
        // edit, undo, or a clip let go of.
        didSet {
            if isLive { liveOrder = LiveSet.compacted(liveOrder, before: oldValue, after: document) }
            if document.lanes.count != oldValue.lanes.count { fitLaneOrder() }
            if let mark = selectedMark, !document.hasMark(mark) { selectedMark = nil }
        }
    }
    private(set) var fileURL: URL?
    private(set) var isDirty = false
    var selection: Set<UUID> = [] {
        didSet {
            if !selection.isEmpty {
                lastPick = .clips
                selectedMark = nil
            }
            // A stem row belongs to the clip it was picked on.
            if selection != oldValue { selectedPart = nil }
            // So does a marked stretch: another clip picked lets go of it.
            if rangeSelections.contains(where: { !selection.contains($0.clip) }) {
                rangeSelections.removeAll { !selection.contains($0.clip) }
            }
        }
    }
    /// The stem row the selected clip was picked on, in an expanded lane:
    /// the inspector's gain and mute then work on that stem. Nil for the clip
    /// itself. Set after `selection`, which clears it.
    var selectedPart: Stem?
    /// The lanes shown with a row per stem under each clip. View state, as
    /// the tool is: not in the mix, not an undo step.
    private(set) var expandedLanes: Set<Int> = []

    /// Expands or folds a lane. Expanding loads the stems' waveforms of the
    /// songs on it that are separated; the others are separated only when
    /// asked to, clip by clip (TimelinePanel), never by expanding.
    func setLaneExpanded(_ lane: Int, _ expanded: Bool) {
        if expanded { expandedLanes.insert(lane) } else { expandedLanes.remove(lane) }
        // Its stems cannot be shown on a strip: asking for them opens it.
        if expanded { collapsedLanes.remove(lane) }
        if !expanded, let id = selection.first, document.clips.first(where: { $0.id == id })?.lane == lane {
            selectedPart = nil
        }
        prepareExpandedStems()
    }

    /// The lanes folded away to a strip (LaneGeometry.collapsedLane), to
    /// leave the room to the others. View state, like `expandedLanes`.
    private(set) var collapsedLanes: Set<Int> = []

    /// Folds a lane to a strip, or opens it again. A folded lane shows no
    /// stem rows; its clips stay where they are and play as before.
    func setLaneCollapsed(_ lane: Int, _ collapsed: Bool) {
        if collapsed {
            if expandedLanes.contains(lane) { setLaneExpanded(lane, false) }
            collapsedLanes.insert(lane)
        } else {
            collapsedLanes.remove(lane)
        }
    }

    /// Which stems an expanded lane has a row for, in the stems' own order:
    /// all four, or the ones switched on in the bar above the ruler. Never
    /// empty - the last one switched off folds the lanes instead. View
    /// state, like `expandedLanes`.
    private(set) var shownStems: [Stem] = Stem.allCases

    /// Whether a stem's rows are on screen: some lane is expanded and the
    /// stem is among those shown.
    func isStemShown(_ stem: Stem) -> Bool {
        !expandedLanes.isEmpty && shownStems.contains(stem)
    }

    /// One of the bar's stem buttons. With no lane expanded it opens every
    /// lane that holds a clip to that stem alone - "show me the vocals".
    /// With lanes open it adds the stem's row to them or takes it away, and
    /// taking the last one away folds the lanes.
    func toggleShownStem(_ stem: Stem) {
        if expandedLanes.isEmpty {
            shownStems = [stem]
            let used = Set(document.clips.map(\.lane))
            expandedLanes = used.isEmpty ? Set(0..<document.laneCount) : used
            collapsedLanes.subtract(expandedLanes)
        } else if shownStems.contains(stem) {
            let rest = shownStems.filter { $0 != stem }
            if rest.isEmpty {
                expandedLanes = []
                shownStems = Stem.allCases
            } else {
                shownStems = rest
            }
        } else {
            shownStems = Stem.allCases.filter { shownStems.contains($0) || $0 == stem }
        }
        // A row that is gone cannot stay picked.
        if let part = selectedPart, !isStemShown(part) { selectedPart = nil }
        prepareExpandedStems()
    }

    /// Every stem row again, on the lanes that are open.
    func showAllStems() {
        shownStems = Stem.allCases
    }

    /// Each lane's own size, by lane, set by dragging its lower edge on the
    /// timeline (LaneGeometry); none set is every lane alike. View state.
    var laneScales: [Int: Double] = [:]
    /// How big the stem rows are against the clip's row, from the Show Lane
    /// menu. View state.
    var stemScale: Double = 1

    /// Stem Focus (StemFocus.swift): a stem pushed up ducks the others as
    /// the mix plays. Remembered on this Mac; the plan is rebuilt at once.
    var stemFocus: Bool = StemFocus.isOn {
        didSet {
            StemFocus.isOn = stemFocus
            rebuild()
        }
    }

    /// Whether clips show their songs' sections - intro, verse, chorus…
    /// (SongSections.swift). Remembered on this Mac. Switched on, the
    /// sections of the songs in the mix are read.
    var showSections: Bool = UserDefaults.standard.object(forKey: "showSections") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showSections, forKey: "showSections")
            prepareSections()
        }
    }

    /// Has the sections of every song in the mix read, while they are shown.
    private func prepareSections() {
        guard showSections, !document.clips.isEmpty else { return }
        library.prepareSections(document.clips.map(\.trackID))
    }

    /// A clip's song where the clip plays it: the pieces of the timeline
    /// that play the file, and where the music in it ends.
    private func sectionGround(_ id: UUID) -> (clip: Clip, grid: SourceGrid, pieces: [SourcePiece], duration: Double)? {
        guard let clip = document.clips.first(where: { $0.id == id }), let grid = library.grid(for: clip.trackID) else { return nil }
        let pieces = ClipGeometry(clip: clip, grid: grid).segments().flatMap { grid.pieces(of: $0) }
        return (clip, grid, pieces, min(grid.soundEndSeconds ?? grid.durationSeconds, grid.durationSeconds))
    }

    /// The section of a clip's song that plays at a timeline beat, and
    /// where on the timeline it lies.
    func section(of id: UUID, atBeat beat: Double) -> PlacedSection? {
        guard let ground = sectionGround(id) else { return nil }
        let sections = library.sections(for: ground.clip.trackID)
        return SectionRules.placed(sections, duration: ground.duration, pieces: ground.pieces)
            .first { beat >= $0.start && beat < $0.end }
    }

    /// Changes the sections of a clip's song by hand: `change` gets the
    /// list as it stands, the moment of the song under `beat`, the song's
    /// grid and how long its music is. From then on the list is the user's
    /// own (`Track.sections`).
    private func editSections(_ id: UUID, atBeat beat: Double,
                              _ change: ([SongSection], Double, SourceGrid, Double) -> [SongSection]) {
        guard let ground = sectionGround(id),
              let seconds = SectionRules.seconds(atBeat: beat, pieces: ground.pieces) else { return }
        let sections = library.sections(for: ground.clip.trackID)
        guard !sections.isEmpty else { return }
        library.setSections(ground.clip.trackID, change(sections, seconds, ground.grid, ground.duration))
    }

    /// Another name for the section under `beat`.
    func nameSection(of id: UUID, atBeat beat: Double, _ kind: SectionKind) {
        editSections(id, atBeat: beat) { sections, seconds, _, _ in
            SectionRules.relabelling(sections, atSeconds: seconds, as: kind)
        }
    }

    /// A new section line on the bar line nearest `beat`.
    func splitSection(of id: UUID, atBeat beat: Double) {
        editSections(id, atBeat: beat) { sections, seconds, grid, duration in
            SectionRules.splitting(sections, atSeconds: grid.nearestBarSeconds(seconds), duration: duration)
        }
    }

    /// The section under `beat` made part of the one before it.
    func joinSection(of id: UUID, atBeat beat: Double) {
        editSections(id, atBeat: beat) { sections, seconds, _, _ in
            SectionRules.joiningWithPrevious(sections, atSeconds: seconds)
        }
    }

    /// The section line nearest `beat` moved to the bar line nearest it.
    func moveSectionLine(of id: UUID, toBeat beat: Double) {
        editSections(id, atBeat: beat) { sections, seconds, grid, duration in
            SectionRules.movingNearestLine(sections, toSeconds: grid.nearestBarSeconds(seconds), duration: duration)
        }
    }

    /// The song's sections given back to the analyser.
    func resetSections(of id: UUID) {
        guard let clip = document.clips.first(where: { $0.id == id }) else { return }
        library.setSections(clip.trackID, nil)
    }

    /// Marks the section under `beat` as the clip's stretch, for Delete,
    /// Copy, Duplicate and the rest (RangeEdit.swift); with `adding` the
    /// other clips keep theirs.
    func selectSection(of id: UUID, atBeat beat: Double, adding: Bool = false) {
        guard let placed = section(of: id, atBeat: beat) else { return }
        selection = adding ? selection.union([id]) : [id]
        tool = .clips
        markRange(ClipRange(clip: id, start: placed.start.rounded(), end: placed.end.rounded()), adding: adding)
    }

    /// What the thing under the pointer is and what can be done with it,
    /// for the tip line at the bottom of the window (Tips.swift). View
    /// state; nil over nothing in particular.
    var hint: String?

    /// How long "Mix the Selection" makes a transition: 0 is the stretch as
    /// it was marked, else this many beats - at the track's ending, or from
    /// where the stretch starts (`selectionMixAtEnd`). Until one is chosen,
    /// as long as a dropped track's mix. Remembered on this Mac.
    var selectionMixBeats: Int = (UserDefaults.standard.object(forKey: "selectionMixBeats") as? Int)
        ?? (AutoMix.maxBeats > 0 ? AutoMix.maxBeats : AutoMix.outroFallback) {
        didSet { UserDefaults.standard.set(selectionMixBeats, forKey: "selectionMixBeats") }
    }
    /// Where a mix of a chosen length goes: at the ending of the track the
    /// stretch was marked on - the mix follows the end of the song - or
    /// from where the stretch starts. Remembered on this Mac.
    var selectionMixAtEnd: Bool = UserDefaults.standard.object(forKey: "selectionMixAtEnd") as? Bool ?? true {
        didSet { UserDefaults.standard.set(selectionMixAtEnd, forKey: "selectionMixAtEnd") }
    }

    /// Every lane back to the same size, and the stem rows to medium.
    func resetLaneHeights() {
        laneScales = [:]
        stemScale = 1
    }

    /// The stems' waveforms of the separated songs on the expanded lanes.
    private func prepareExpandedStems() {
        let tracks = document.clips.filter { expandedLanes.contains($0.lane) }.map(\.trackID)
        guard !tracks.isEmpty else { return }
        library.prepareStemWaveforms(tracks)
    }
    /// The transition bar picked in the strip under the ruler. Picking one
    /// lets go of the clips, so Delete and ⇧⌘X mean the bar.
    var selectedMark: MarkRef?
    /// Which was picked last, clips on the timeline or a row in the library:
    /// Edit Beatgrid opens that one's track.
    enum PickSource { case clips, library }
    var lastPick: PickSource = .clips
    /// A message for the user - an edit that was refused, a file that would
    /// not open. Shown once and cleared by the view.
    var message: String?

    /// The live set (see LiveSet): its own session in its own tab, at most
    /// three clips, never saved.
    let isLive: Bool
    /// Grows by the beats the live set moved back by each time it let go of
    /// what had played, so the timeline can scroll with it and the picture
    /// stays still.
    private(set) var liveShift = 0
    @ObservationIgnored private var liveTimer: Timer?
    /// The autosave's clock, and the mix as it was last written there.
    @ObservationIgnored private var autosaveTimer: Timer?
    @ObservationIgnored private var autosaved: MixDocument?
    /// The Rec button (see KnobRecorder): the mix only, never the live set.
    @ObservationIgnored private var recorder: KnobRecorder?
    var isRecording = false {
        didSet { recorder?.armed = isRecording }
    }
    /// The other tab's session - the live set for the mix, the mix for the
    /// live set. There is one output: the two must not play over each other.
    @ObservationIgnored weak var partner: MixSession?
    /// Auto: whenever nothing waits in the playing set, the next track of
    /// the library's visible order goes in with a Beatmix 4. Off at every
    /// launch.
    var autoOn = false
    /// The track that went into the set last, by any means; Auto takes the
    /// one after it. One id, not a history.
    private(set) var lastAdded: UUID?

    private(set) var canUndo = false
    private(set) var canRedo = false
    @ObservationIgnored private var history = UndoHistory<MixDocument>()

    /// The plan the engine is playing, for the view's tempo readout and the
    /// warnings it shows on clips.
    private(set) var plan: RenderPlan?

    /// The mixes in the working directory's Mixes folder, newest first, for
    /// File › Open Mix.
    private(set) var mixFiles: [URL] = []
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    @ObservationIgnored private var defaultsObserver: NSObjectProtocol?
    /// The loudness target from Settings, as the plan was last built with it.
    @ObservationIgnored private var loudnessTarget = LoudnessTarget.current()

    /// - Parameter live: a live set rather than a mix. Its owner wires the
    ///   library's track changes to both sessions (see AppModel).
    init(library: Library, live: Bool = false) {
        self.library = library
        isLive = live
        // A mix opens with four lanes (Clip.newMixLanes); a live set keeps
        // the two its rows are built on.
        if !live { document = MixDocument(laneCount: Clip.newMixLanes) }
        rebuild()
        if live {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pruneLive()
                    self?.autoTick()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            liveTimer = timer
        }
        if let failure = engine.failure { message = failure }
        if !live { recorder = KnobRecorder(session: self) }
        if !live {
            // The autosave (MixRecovery.swift): the mix only - a live set
            // is never saved, so there is nothing of it to keep.
            let timer = Timer(timeInterval: MixRecovery.interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.autosave() }
            }
            RunLoop.main.add(timer, forMode: .common)
            autosaveTimer = timer
        }
        refreshMixFiles()
        // A mix copied into the folder in Finder shows up once Ultramix is in
        // front again; the folder is not watched while nobody can open a menu.
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshMixFiles() }
        }
        // Any default changing posts this, so the plan is rebuilt only
        // when the target itself changed.
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let target = LoudnessTarget.current()
                guard target != self.loudnessTarget else { return }
                self.loudnessTarget = target
                self.rebuild()
            }
        }
    }

    var grids: GridLookup {
        let library = library
        return { library.grid(for: $0) }
    }

    var tempo: TempoMap { plan?.tempo ?? document.tempoMap(grids) }

    // MARK: - Editing

    var title: String {
        isLive ? "Live Set" : fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled Mix"
    }

    var endBeat: Double { document.endBeat(grids) }

    var usedTracks: Set<UUID> { Set(document.clips.map(\.trackID)) }

    /// - Parameter quiet: a refused change says nothing. A drag that runs
    ///   into a neighbouring clip simply stops there; a message box on every
    ///   mouse movement would be worse than useless.
    func perform(undoable: Bool = true, quiet: Bool = false, _ change: (inout MixDocument) throws -> Void) {
        var copy = document
        do {
            try change(&copy)
        } catch {
            if !quiet { message = error.localizedDescription }
            return
        }
        guard copy != document else { return }
        if isLive, let refusal = LiveSet.refusal(before: document.clips.count, after: copy.clips.count) {
            if !quiet { message = refusal }
            return
        }
        if isLive {
            // What has played keeps its tempo (see LiveSet.protectPast). An
            // edit that still moves the clock while the set plays - a tempo
            // point dragged behind the playhead - is refused rather than
            // heard as a jump.
            let playhead = playheadBeat()
            copy = LiveSet.protectPast(copy, old: document, playhead: playhead)
            if isPlaying, LiveSet.clockMoved(copy, old: document, playhead: playhead, grids: grids) {
                if !quiet { message = "That would change the tempo of what has already played. Stop the set to change it." }
                return
            }
            let known = Set(document.clips.map(\.id))
            if let newest = copy.clips.last(where: { !known.contains($0.id) }) { lastAdded = newest.trackID }
        }
        if undoable { history.record(document) }
        document = copy
        isDirty = true
        selection = selection.filter { id in document.clips.contains { $0.id == id } }
        refreshUndo()
        rebuild()
    }

    /// Records the document once, before a drag starts changing it.
    func beginGesture() {
        history.record(document)
        refreshUndo()
    }

    func undo() {
        guard let previous = history.undo(from: document) else { return }
        document = previous
        isDirty = true
        refreshUndo()
        rebuild()
    }

    func redo() {
        guard let next = history.redo(from: document) else { return }
        document = next
        isDirty = true
        refreshUndo()
        rebuild()
    }

    private func refreshUndo() {
        canUndo = history.canUndo
        canRedo = history.canRedo
    }

    // MARK: - Clips

    /// A song dropped on a lane before it was in the library: where it
    /// goes once its analysis has found a beatgrid. Nothing is drawn in the
    /// meantime - the clip cannot be sized without the grid.
    struct Placement {
        let lane: Int?
        let startBeat: Double
        /// Exactly there: not moved to where its mix begins (`addTrack`).
        var exact = false
    }

    /// Songs being imported and analysed for a place on the timeline.
    private(set) var awaitingPlacement: [UUID: Placement] = [:]

    /// Imports a song file and puts it where it was dropped once it is
    /// analysed - at once if it is in the library already and analysed.
    /// False when the file is not a song that can be imported.
    @discardableResult
    func addFile(_ url: URL, lane: Int?, startBeat: Double, exact: Bool = false) -> Bool {
        guard let id = library.importResolving([url]).first ?? nil else { return false }
        awaitingPlacement[id] = Placement(lane: lane, startBeat: startBeat, exact: exact)
        placeAwaited(id)
        return true
    }

    /// Called whenever a track changes: a song waiting for its analysis is
    /// placed when the analysis is done, and given up when it failed.
    func placeAwaited(_ trackID: UUID) {
        guard let placement = awaitingPlacement[trackID] else { return }
        guard let track = library.track(trackID) else {
            awaitingPlacement[trackID] = nil
            return
        }
        switch track.state {
        case .pending, .running:
            return
        case .failed:
            awaitingPlacement[trackID] = nil
            message = "“\(track.displayName)” could not be read, so it was not put into the mix."
        case .done:
            awaitingPlacement[trackID] = nil
            addTrack(trackID, lane: placement.lane, startBeat: placement.startBeat, exact: placement.exact)
        }
    }

    /// Puts a track into the mix: where it was dropped (`lane`,
    /// `startBeat`), or with neither at the end of the mix.
    ///
    /// A drop with Auto Mix on and a length chosen snaps to its mix: over a
    /// track that still plays, it starts where the mix begins - that many
    /// beats before that track ends - instead of waiting there in silence
    /// (`MixDocument.addClipAtMix`). `exact` - ⌥ held while dropping -
    /// leaves it exactly where it was let go.
    func addTrack(_ trackID: UUID, lane: Int? = nil, startBeat: Double? = nil, exact: Bool = false) {
        guard let grid = library.grid(for: trackID) else {
            message = "That track has no beatgrid yet - wait for its analysis to finish."
            return
        }
        var added: UUID?
        let before = document
        let grids = grids
        let sections = sectionLookup
        let setting = autoMixBeats
        let snaps = autoMix && !isLive && !exact && setting != 0
        perform { document in
            if snaps, let lane, let startBeat {
                added = try document.addClipAtMix(trackID: trackID, grid: grid, lane: lane, startBeat: startBeat,
                                                  setting: setting, sections: sections, grids: grids)
            } else {
                added = try document.addClip(trackID: trackID, grid: grid, lane: lane, startBeat: startBeat, grids: grids)
            }
        }
        if let added {
            // Dropped over the end of another record: that is the mix.
            if document.clips.contains(where: { $0.id == added }) { remix([added], from: before) }
            selection = [added]
            tool = .clips
        }
    }

    /// Adds tracks one after another at the end of the mix, each with a
    /// beatmix of `beatmix` into it (see Beatmix.swift). One undo step for
    /// all of them; if one cannot be placed, none is. The length is remembered
    /// - loops made in the beatgrid editor are added with it - unless
    /// `remember` is false.
    func addTracks(_ trackIDs: [UUID], beatmix: BeatmixLength, remember: Bool = true) {
        guard !trackIDs.isEmpty else { return }
        if remember { beatmixLength = beatmix }
        guard trackIDs.allSatisfy({ library.grid(for: $0) != nil }) else {
            message = trackIDs.count == 1
                ? "That track has no beatgrid yet - wait for its analysis to finish."
                : "Not every one of these tracks has a beatgrid yet - wait for their analysis to finish."
            return
        }
        let library = library
        let step = isLive && beatmix == .noTransition
        var added: [UUID] = []
        perform { document in
            added = []
            for id in trackIDs {
                guard let grid = library.grid(for: id) else { continue }
                added.append(try document.addClip(trackID: id, grid: grid, beatmix: beatmix, grids: grids,
                                                  stepTempo: step))
            }
        }
        if !added.isEmpty, document.clips.contains(where: { $0.id == added[0] }) {
            selection = Set(added)
            tool = .clips
        }
    }

    /// Puts one track into the mix at the playhead with a beatmix of
    /// `beatmix` from the record playing there (see `insertClip`). One undo
    /// step. The toolbar's length is left as it is - that button still adds
    /// at the end.
    func insertTrack(_ trackID: UUID, beatmix: BeatmixLength) {
        guard let grid = library.grid(for: trackID) else {
            message = "That track has no beatgrid yet - wait for its analysis to finish."
            return
        }
        let playhead = playheadBeat()
        // In a live set nothing playing at the playhead is ordinary, and
        // the track is simply the next in the queue: the same beatmix at
        // the end of the set. A mix keeps the refusal.
        if isLive, !document.clips.isEmpty, document.playing(atBeat: playhead, grids: grids) == nil {
            addTracks([trackID], beatmix: beatmix, remember: false)
            return
        }
        var added: UUID?
        perform { document in
            added = try document.insertClip(trackID: trackID, grid: grid, beatmix: beatmix,
                                            atBeat: playhead, grids: grids)
        }
        if let added, document.clips.contains(where: { $0.id == added }) {
            selection = [added]
            tool = .clips
        }
    }

    /// A track's intro and outro as its loudness shows them, for the model
    /// - `StructureLookup`. Worked out when asked for: a pass over the
    /// profile's bars, a few hundred numbers.
    var structures: StructureLookup {
        let library = library
        return { id in
            guard let profile = library.loudness[id], let grid = library.grid(for: id) else { return nil }
            return TrackStructure.analyse(hops: profile.hops, grid: grid)
        }
    }

    /// Adds tracks one after another at the end of the mix, each with a
    /// Smart Mix into it: the beatmix as long as the incoming record's intro
    /// and the outgoing record's outro allow, ending where that outro does
    /// (MixStructure.swift). One undo step for all of them; if one cannot be
    /// placed, none is. The toolbar's length is left as it is.
    func addTracksSmart(_ trackIDs: [UUID]) {
        guard !trackIDs.isEmpty else { return }
        guard trackIDs.allSatisfy({ library.grid(for: $0) != nil }) else {
            message = trackIDs.count == 1
                ? "That track has no beatgrid yet - wait for its analysis to finish."
                : "Not every one of these tracks has a beatgrid yet - wait for their analysis to finish."
            return
        }
        let library = library
        let structures = structures
        var added: [UUID] = []
        perform { document in
            added = []
            for id in trackIDs {
                guard let grid = library.grid(for: id) else { continue }
                added.append(try document.addClipSmart(trackID: id, grid: grid, structures: structures,
                                                       grids: grids))
            }
        }
        if !added.isEmpty, document.clips.contains(where: { $0.id == added[0] }) {
            selection = Set(added)
            tool = .clips
        }
    }

    /// A track's cue points, for the model - `CueLookup`.
    var cues: CueLookup { { [library] in library.cuePoints(for: $0) } }

    /// Puts one track into the mix at the next cue point of the record
    /// playing. One undo step, and the toolbar's length is left as it is,
    /// as At Playhead leaves it.
    func insertTrackAtCue(_ trackID: UUID, beatmix: BeatmixLength) {
        guard let grid = library.grid(for: trackID) else {
            message = "That track has no beatgrid yet - wait for its analysis to finish."
            return
        }
        let playhead = playheadBeat()
        let cues = cues
        var added: UUID?
        perform { document in
            added = try document.insertClip(trackID: trackID, grid: grid, beatmix: beatmix,
                                            atCueAfter: playhead, cues: cues, grids: grids)
        }
        if let added, document.clips.contains(where: { $0.id == added }) {
            selection = [added]
            tool = .clips
        }
    }

    // MARK: - Loops

    /// Puts the region marked in the beatgrid editor into the mix as a
    /// looping clip: at the end of the mix with `beatmix`, or at the
    /// playhead when `atPlayhead` says so. The
    /// loop is the same kind of clip a dragged-out loop is; only the way it
    /// is placed is new.
    func addLoop(_ trackID: UUID, region: LoopRegion, repeats: Int, beatmix: BeatmixLength,
                 atPlayhead: Bool = false) {
        guard let grid = library.grid(for: trackID) else {
            message = "That track has no beatgrid yet - wait for its analysis to finish."
            return
        }
        guard let draft = ClipDraft.loop(region: region, grid: grid, repeats: repeats) else {
            message = "The marked stretch is too short to loop - mark at least a beat of the song."
            return
        }
        let playhead = playheadBeat()
        var added: UUID?
        perform { document in
            if atPlayhead {
                added = try document.insertClip(trackID: trackID, grid: grid, beatmix: beatmix,
                                                atBeat: playhead, grids: grids, draft: draft)
            } else {
                added = try document.addClip(trackID: trackID, grid: grid, beatmix: beatmix, grids: grids,
                                             stepTempo: isLive && beatmix == .noTransition, draft: draft)
            }
        }
        if let added, document.clips.contains(where: { $0.id == added }) {
            selection = [added]
            tool = .clips
        }
    }

    /// Adds library tracks the way `mode` says - Return and double-click.
    /// A beatmix at the end leaves the toolbar's length as it is.
    func add(_ trackIDs: [UUID], mode: LibraryAddMode) {
        switch mode {
        case .plain:
            // Added without a place of their own - a double-click, Return -
            // they go on the end of the mix, each with its mix planned.
            if autoMix, smartMix, !isLive, !document.clips.isEmpty || trackIDs.count > 1,
               trackIDs.allSatisfy({ library.grid(for: $0) != nil }) {
                addTracksPlanned(trackIDs)
            } else {
                trackIDs.forEach { addTrack($0) }
            }
        case .smart:
            addTracksSmart(trackIDs)
        case .end(let length):
            addTracks(trackIDs, beatmix: length, remember: false)
        case .playhead(let length):
            guard trackIDs.count == 1, let id = trackIDs.first else {
                if trackIDs.count > 1 { message = "At Playhead adds one track at a time." }
                return
            }
            insertTrack(id, beatmix: length)
        case .cue(let length):
            guard trackIDs.count == 1, let id = trackIDs.first else {
                if trackIDs.count > 1 { message = "At Cue adds one track at a time." }
                return
            }
            insertTrackAtCue(id, beatmix: length)
        }
    }

    // MARK: - A stretch of a clip

    //
    // See RangeEdit.swift. A drag in a clip's body marks a stretch of it;
    // while one is marked, Copy, Cut, Delete, Duplicate and Split mean the
    // stretch and not the whole clip.

    /// The stretch marked on the timeline, in timeline beats. Picking
    /// another clip lets go of it (`selection`).
    var rangeSelection: ClipRange? {
        get { rangeSelections.last }
        set { rangeSelections = newValue.map { [$0] } ?? [] }
    }
    /// Every stretch marked, at most one per clip - ⇧-dragging in another
    /// clip adds one. The last is the one Copy, Cut and the rest work on;
    /// a transition goes over all of them (`applyTransitionToRanges`).
    var rangeSelections: [ClipRange] = []

    /// Marks a stretch on a clip, in place of the one it had; with `adding`
    /// the other clips keep theirs.
    func markRange(_ range: ClipRange, adding: Bool) {
        var ranges = adding ? rangeSelections.filter { $0.clip != range.clip } : []
        ranges.append(range)
        if ranges != rangeSelections { rangeSelections = ranges }
    }

    /// The marked stretches as they can be used, in the order marked.
    var activeRanges: [ClipRange] {
        let grids = grids
        return rangeSelections.compactMap { document.heldRange($0, grids: grids) }
    }
    /// What was copied last, for Paste. Kept for the session; not the
    /// system's pasteboard, which a clip means nothing to.
    private(set) var clipboard: ClipClipboard?
    /// The snap to go back to when snapping to beats is switched off again.
    @ObservationIgnored private var snapBeforeFree: MoveMode = .full

    /// The automation points selected on the timeline. Here rather than in
    /// the view so Copy, Cut and Paste in the menu bar can reach them.
    var pointSelection: AutomationSelection?
    /// Points copied last (PointEdit.swift).
    private(set) var pointClipboard: PointClipboard?
    /// A stretch's automation copied last, without its audio.
    private(set) var automationClipboard: AutomationClipboard?
    /// Which was copied last - a stretch of clip, points, or a stretch's
    /// automation: Paste puts that.
    private enum Copied { case clip, points, automation }
    @ObservationIgnored private var lastCopied: Copied = .clip

    // MARK: Audio or automation

    /// Copies the marked stretch's audio alone - the clip without anything
    /// drawn on it.
    func copyAudio() {
        guard copyRange(), let board = clipboard else { return }
        clipboard = board.audioOnly
    }

    /// Copies the automation over the marked stretch, every row and kind,
    /// without the audio - for putting the same moves on another lane.
    @discardableResult
    func copyAutomation() -> Bool {
        guard let range = activeRange else {
            message = "Mark a stretch of a clip to copy its automation."
            return false
        }
        do {
            automationClipboard = try document.copiedAutomation(range, grids: grids)
            lastCopied = .automation
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    /// Copies the automation over the marked stretch and takes it away; the
    /// audio stays.
    func cutAutomation() {
        guard let range = activeRange, copyAutomation() else { return }
        let grids = grids
        perform { try $0.clearAutomation(range, grids: grids) }
    }

    /// Puts copied automation down: from the start of a stretch marked on
    /// another clip - mark the same bars on the other lane to make them
    /// match - or else at the playhead, on the selected clip there or the
    /// clip under it on the lane it came from.
    func pasteAutomation() {
        guard let board = automationClipboard else { return }
        let grids = grids
        let target: (clip: UUID, beat: Double)
        if let range = activeRange {
            target = (range.clip, range.start)
        } else {
            let playhead = playheadBeat()
            let under = document.clips.filter { clip in
                document.geometry(clip, grids).map { $0.start <= playhead && playhead < $0.end } ?? false
            }
            guard let clip = under.first(where: { selection.contains($0.id) })
                ?? under.first(where: { $0.lane == board.lane }) ?? under.first else {
                message = "Mark a stretch on a clip, or put the playhead over one, to paste the automation there."
                return
            }
            target = (clip.id, playhead)
        }
        perform { try $0.pasteAutomation(board, into: target.clip, atBeat: target.beat, grids: grids) }
        if board.rows.contains(where: { $0.part != nil }) { separateForStemSwitches() }
    }

    var canPasteAutomation: Bool { automationClipboard != nil }

    /// The transition chosen under Transition, written over the marked
    /// stretches: an outro marked on one clip and an intro on another, or
    /// one stretch (MixDocument.applyTransition). One undo step.
    func applyTransitionToRanges(_ choice: TransitionChoice? = nil) {
        let grids = grids
        let use = choice ?? .preset(transitionStyle)
        // A length chosen in the menu, at the ending: the stretch says
        // which track, and the mix goes over its end (AutoMix.swift).
        if selectionMixBeats != 0, selectionMixAtEnd {
            let marked = activeRanges
            guard !marked.isEmpty else { return }
            let setting = selectionMixBeats
            let sections = sectionLookup
            let tempo = mixTempo
            perform { try $0.applyTransitionAtEnds(use, over: marked, setting: setting, sections: sections, tempoInMix: tempo, grids: grids) }
            if case .preset(let style) = use, style.usesStems { separateForStemSwitches() }
            return
        }
        // Or that many beats from where each stretch starts, held to its
        // clip.
        let beats = Double(selectionMixBeats)
        let ranges = activeRanges.compactMap { range -> ClipRange? in
            guard beats > 0 else { return range }
            return document.heldRange(ClipRange(clip: range.clip, start: range.start, end: range.start + beats), grids: grids)
        }
        guard !ranges.isEmpty else { return }
        perform { try $0.applyTransition(use, over: ranges, grids: grids) }
        if case .preset(let style) = use, style.usesStems { separateForStemSwitches() }
    }

    /// One click: `style` written at the ending of the selected tracks -
    /// over the end of the overlap with the track after, as long as a
    /// dropped track's mix (`MixDocument.mixEndings`). One undo step; the
    /// style becomes the one ⇧⌘X applies next.
    func mixSelectedEndings(_ style: TransitionStyle) {
        let ids = selection
        guard !ids.isEmpty else { return }
        transitionStyle = style
        let grids = grids
        let sections = sectionLookup
        let setting = autoMixBeats
        let tempo = mixTempo
        perform { try $0.mixEndings(of: ids, choice: .preset(style), setting: setting, sections: sections, tempoInMix: tempo, grids: grids) }
        if style.usesStems { separateForStemSwitches() }
    }

    /// The track after the clip `id` brought in at `beat` - the start of a
    /// section, from its menu - and the mix written from there
    /// (`MixDocument.bringNext`). One undo step.
    func bringNextTrack(into id: UUID, atBeat beat: Double) {
        let grids = grids
        let style = autoMixStyle
        var brought: UUID?
        let tempo = mixTempo
        perform { brought = try $0.bringNext(into: id, atBeat: beat, style: style, tempoInMix: tempo, grids: grids) }
        guard let brought, document.clips.contains(where: { $0.id == brought }) else { return }
        rangeSelection = nil
        selection = [brought]
        if document.clips.contains(where: { $0.automation.transitions.contains { $0.style?.usesStems ?? false } }) {
            separateForStemSwitches()
        }
    }

    private var hasPoints: Bool { !(pointSelection?.isEmpty ?? true) }

    /// ⌘C: the selected points if there are any, else the marked stretch
    /// or the selected clip.
    func copy() {
        if hasPoints, let selection = pointSelection {
            pointClipboard = document.copiedPoints(selection)
            lastCopied = .points
        } else if copyRange() {
            lastCopied = .clip
        }
    }

    func cut() {
        if hasPoints, let selection = pointSelection {
            copy()
            deleteAutomation(selection)
            pointSelection = nil
        } else {
            cutRange()
            lastCopied = .clip
        }
    }

    /// ⌘V: what was copied last, at the playhead.
    func paste() {
        switch lastCopied {
        case .points: pastePoints()
        case .automation: pasteAutomation()
        case .clip: pasteClipboard()
        }
    }

    var canPasteAnything: Bool {
        switch lastCopied {
        case .points: pointClipboard != nil
        case .automation: automationClipboard != nil
        case .clip: clipboard != nil
        }
    }

    /// Copied points onto the clip at the playhead: the selected clip if it
    /// is there, else the clip under the playhead on the lane they came
    /// from, else on any lane. They are selected afterwards, to be moved.
    func pastePoints() {
        guard let board = pointClipboard else { return }
        let playhead = playheadBeat()
        let grids = grids
        let under = document.clips.filter { clip in
            document.geometry(clip, grids).map { $0.start <= playhead && playhead < $0.end } ?? false
        }
        guard let target = under.first(where: { selection.contains($0.id) })
            ?? under.first(where: { $0.lane == board.lane }) ?? under.first else {
            message = "Put the playhead over a clip to paste the points there."
            return
        }
        var pasted: AutomationSelection?
        perform { pasted = try $0.pastePoints(board, into: target.id, atBeat: playhead, grids: grids) }
        guard let pasted else { return }
        pointSelection = pasted
        selection = [target.id]
        // Where they show: their kind's lane, their stem's row.
        if let part = board.part, !isStemShown(part) { toggleShownStem(part) }
        if board.part != nil, !expandedLanes.contains(target.lane) { setLaneExpanded(target.lane, true) }
        if tool != .clips || board.part == nil || board.kind != .volume {
            tool = TimelineTool.allCases.first { $0.kind == board.kind } ?? tool
        }
    }

    /// A value typed in for points: `point` alone, or every selected point
    /// when it is one of several selected.
    func setPointValue(_ value: Double, for point: NodeReadout) {
        var target = AutomationSelection(kind: point.kind, part: point.part, nodes: [point.clip: [point.node]])
        if let picked = pointSelection, picked.kind == point.kind, picked.part == point.part,
           picked.contains(point.node, clip: point.clip) {
            target = picked
        }
        var result: AutomationSelection?
        perform { result = $0.setPointValues(target, to: value) }
        if let result, target == pointSelection { pointSelection = result }
    }

    /// A stem preset over the marked stretch (PointEdit.swift); its lane is
    /// opened to the stem rows, where it shows.
    func applyStemPresetToRange(_ preset: StemPreset) {
        guard let range = activeRange else { return }
        let grids = grids
        perform { try $0.applyStemPreset(preset, over: range, grids: grids) }
        separateForStemSwitches()
        if let lane = document.clips.first(where: { $0.id == range.clip })?.lane, !expandedLanes.contains(lane) {
            setLaneExpanded(lane, true)
        }
    }

    /// A filter sweep over the marked stretch, and that filter's lane shown.
    func applyFilterSweepToRange(_ sweep: FilterSweep, closing: Bool) {
        guard let range = activeRange else { return }
        let grids = grids
        perform { try $0.applyFilterSweep(sweep, closing: closing, over: range, grids: grids) }
        tool = sweep == .highPass ? .highPass : .lowPass
    }

    /// Where [ and ] go: the starts of the transition bars, or, with none,
    /// the starts of the clips - in order, each once.
    var jumpPoints: [Double] {
        let grids = grids
        let marks = document.placedMarks(grids).map(\.start)
        let points = marks.isEmpty ? document.clips.compactMap { document.geometry($0, grids)?.start } : marks
        return Array(Set(points.map { ($0 * 1000).rounded() / 1000 })).sorted()
    }

    /// The playhead to the next transition (`direction` 1) or the one before
    /// (-1). Returns where it went, nil when there is none that way.
    @discardableResult
    func jump(_ direction: Int) -> Double? {
        let here = playheadBeat()
        let points = jumpPoints
        let target = direction > 0 ? points.first { $0 > here + 0.01 } : points.last { $0 < here - 0.01 }
        guard let target else { return nil }
        seek(toBeat: max(0, target))
        return target
    }

    /// The marked stretch as it can be used: on whole beats, inside its
    /// clip. Nil when nothing is marked or its clip is gone.
    var activeRange: ClipRange? {
        let grids = grids
        return rangeSelection.flatMap { document.heldRange($0, grids: grids) }
    }

    /// What Copy and Cut take: the marked stretch, or - with none - the one
    /// selected clip as a whole.
    private var copyTarget: ClipRange? {
        if let range = activeRange { return range }
        guard selection.count == 1, let id = selection.first,
              let clip = document.clips.first(where: { $0.id == id }),
              let shape = document.geometry(clip, grids) else { return nil }
        return ClipRange(clip: id, start: shape.start, end: shape.end)
    }

    var canCopy: Bool { copyTarget != nil }
    var canPaste: Bool { clipboard != nil }

    /// How many beats the grid a stretch and a paste snap to is: the Move
    /// mode's step, a bar while that is off.
    /// A stretch is held to whole beats, so a grid finer than a beat - or
    /// none - is a beat here.
    var snapStep: Int { max(1, Int(moveMode.step ?? Double(Clip.beatsPerBar))) }

    /// How far ⌥← and ⌥→ move the selected clips: a beat, or the Move grid
    /// where that is finer - an eighth, a sixteenth. With no grid, a
    /// sixteenth: a step has to be some size.
    var nudgeStep: Double {
        guard let step = moveMode.step else { return 1 }
        return step == 0 ? 0.25 : min(step, 1)
    }

    /// G, and the Snap button: between the grid that was set - bars, half
    /// bars, beats, eighths, sixteenths - and none at all, where a dragged
    /// clip goes exactly where it is let go.
    func toggleSnap() {
        if moveMode == .free {
            moveMode = snapBeforeFree
        } else {
            if moveMode != .off { snapBeforeFree = moveMode }
            moveMode = .free
        }
    }

    @discardableResult
    func copyRange() -> Bool {
        guard let range = copyTarget else { return false }
        do {
            clipboard = try document.copied(range, grids: grids)
            lastCopied = .clip
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func cutRange() {
        guard let range = copyTarget, copyRange() else { return }
        let grids = grids
        perform { try $0.deleteRange(range, grids: grids) }
        rangeSelection = nil
    }

    /// Delete: the marked stretch out of the song and the gap closed - the
    /// rest of the song and the mix after it move back (RangeEdit.swift).
    func deleteRange() {
        guard let range = activeRange else { return }
        let grids = grids
        perform { try $0.deleteRangeClosingGap(range, grids: grids) }
        rangeSelection = nil
    }

    /// The marked stretch out, the gap left where it was.
    func deleteRangeLeavingGap() {
        guard let range = activeRange else { return }
        let grids = grids
        perform { try $0.deleteRange(range, grids: grids) }
        rangeSelection = nil
    }

    /// Tracks dropped together on the timeline: the first where it was
    /// dropped, each of the others after the one before, overlapping it by
    /// Auto Mix's length (32 beats for the whole overlap), and every one
    /// mixed into the next as Auto Mix mixes a drop. One undo step.
    func addTracksChained(_ ids: [UUID], lane: Int?, startBeat: Double, exact: Bool = false) {
        guard let first = ids.first else { return }
        guard ids.allSatisfy({ library.grid(for: $0) != nil }) else {
            message = "Not every one of these tracks has a beatgrid yet - wait for their analysis to finish."
            return
        }
        let library = library
        let before = document
        let overlap = BeatmixLength(rawValue: autoMixBeats > 0 ? autoMixBeats : 32) ?? .beats32
        var added: [UUID] = []
        let grids = grids
        let sections = sectionLookup
        let setting = autoMixBeats
        let snaps = autoMix && !isLive && !exact && setting != 0
        // Several songs with Auto Mix planning: each pair gets its own mix
        // (SmartMix.swift), and the songs their order first if that is on.
        if autoMix, smartMix, !isLive, ids.count > 1 {
            let ordered = arrangeDrop ? arrangedForDrop(ids, atBeat: startBeat) : ids
            let (style, tempo, structures, keys) = (autoMixStyle, mixTempo, structures, keyLookup)
            perform { document in
                added = []
                guard let lead = ordered.first, let grid = library.grid(for: lead) else { return }
                // The first where it was dropped, mixed as a single drop is.
                let id: UUID
                if snaps, let lane {
                    id = try document.addClipAtMix(trackID: lead, grid: grid, lane: lane, startBeat: startBeat,
                                                   setting: setting, sections: sections, grids: grids)
                } else {
                    id = try document.addClip(trackID: lead, grid: grid, lane: lane, startBeat: startBeat, grids: grids)
                }
                added.append(id)
                document.remix([id], from: before, style: style, maxBeats: setting, sections: sections,
                               tempoInMix: tempo, grids: grids)
                for track in ordered.dropFirst() {
                    guard let grid = library.grid(for: track) else { continue }
                    added.append(try document.addClipPlanned(trackID: track, grid: grid, house: style, structures: structures,
                                                             keys: keys, tempoInMix: tempo, grids: grids).id)
                }
            }
            guard !added.isEmpty, document.clips.contains(where: { $0.id == added[0] }) else { return }
            if document.clips.contains(where: { $0.automation.transitions.contains { $0.style?.usesStems ?? false } }) {
                separateForStemSwitches()
            }
            selection = Set(added)
            tool = .clips
            return
        }
        perform { document in
            added = []
            guard let grid = library.grid(for: first) else { return }
            // The first snaps to its mix as a single drop does (`addTrack`).
            if snaps, let lane {
                added.append(try document.addClipAtMix(trackID: first, grid: grid, lane: lane, startBeat: startBeat,
                                                       setting: setting, sections: sections, grids: grids))
            } else {
                added.append(try document.addClip(trackID: first, grid: grid, lane: lane, startBeat: startBeat, grids: grids))
            }
            for id in ids.dropFirst() {
                guard let grid = library.grid(for: id) else { continue }
                added.append(try document.addClip(trackID: id, grid: grid, beatmix: overlap, grids: grids))
            }
        }
        guard !added.isEmpty, document.clips.contains(where: { $0.id == added[0] }) else { return }
        remix(Set(added), from: before)
        selection = Set(added)
        tool = .clips
    }

    /// Tracks put on the end of the mix one after another, each with its
    /// mix planned (`MixDocument.addClipPlanned`) - and, several at once,
    /// in order by tempo and key first if that is on. One undo step.
    func addTracksPlanned(_ trackIDs: [UUID]) {
        guard !trackIDs.isEmpty else { return }
        let library = library
        let grids = grids
        let ordered = trackIDs.count > 1 && arrangeDrop ? arrangedForDrop(trackIDs, atBeat: nil) : trackIDs
        let (style, tempo, structures, keys) = (autoMixStyle, mixTempo, structures, keyLookup)
        var added: [UUID] = []
        perform { document in
            added = []
            for track in ordered {
                guard let grid = library.grid(for: track) else { continue }
                added.append(try document.addClipPlanned(trackID: track, grid: grid, house: style, structures: structures,
                                                         keys: keys, tempoInMix: tempo, grids: grids).id)
            }
        }
        guard !added.isEmpty, document.clips.contains(where: { $0.id == added[0] }) else { return }
        if document.clips.contains(where: { $0.automation.transitions.contains { $0.style?.usesStems ?? false } }) {
            separateForStemSwitches()
        }
        selection = Set(added)
        tool = .clips
    }

    /// A drop's songs in the order Auto Mix would play them
    /// (`SmartMix.arranged`): on from the song the drop lands on - or, with
    /// no place given, the song the mix ends on - and otherwise up from the
    /// slowest.
    private func arrangedForDrop(_ ids: [UUID], atBeat beat: Double?) -> [UUID] {
        let grids = grids
        let entries = ids.compactMap { id in
            library.grid(for: id).map { SmartMix.Entry(id: id, bpm: $0.bpm, key: library.track(id)?.key?.key) }
        }
        guard entries.count == ids.count else { return ids }
        let under = document.clips
            .compactMap { clip in document.geometry(clip, grids).map { (clip, $0) } }
            .filter { placed in beat.map { placed.1.start < $0 && $0 < placed.1.end } ?? true }
            .max { $0.1.end < $1.1.end }
        let reference = under.flatMap { clip, _ in
            grids(clip.trackID).map { MixMatch.Reference(bpm: clip.targetBPM ?? $0.bpm, key: library.track(clip.trackID)?.key?.key) }
        }
        return SmartMix.arranged(entries, after: reference)
    }

    // MARK: - The order of the songs

    /// Puts the song `id` where it was let go - `beat`, its left edge - in
    /// the order of the mix: the songs that start before that stay before
    /// it, the rest make room (`MixDocument.reorder`). `before` is the mix
    /// as it was when the drag began; the drag's own move is undone first.
    func reorderSong(_ id: UUID, toBeat beat: Double, from before: MixDocument) {
        let grids = grids
        let order = before.songOrder(grids)
        let index = order.firstIndex { other in
            other != id && (before.clips.first { $0.id == other }.flatMap { before.geometry($0, grids)?.start } ?? 0) > beat
        } ?? order.count
        reorderSong(id, toIndex: index, from: before, undoable: false)
    }

    /// One place earlier (-1) or later (1) in the order.
    func moveSong(_ id: UUID, by step: Int) {
        let order = document.songOrder(grids)
        guard let from = order.firstIndex(of: id) else { return }
        let index = step < 0 ? from - 1 : from + 2
        guard index >= 0, index <= order.count else { return }
        reorderSong(id, toIndex: index, from: document, undoable: true)
    }

    private func reorderSong(_ id: UUID, toIndex index: Int, from before: MixDocument, undoable: Bool) {
        let grids = grids
        let (style, tempo) = (autoMixStyle, mixTempo)
        let beats = autoMixBeats > 0 ? autoMixBeats : 32
        let structures: StructureLookup? = smartMix ? self.structures : nil
        let keys = keyLookup
        perform(undoable: undoable) { document in
            var attempt = before
            try attempt.reorder(id, toIndex: index, style: style, beats: beats, structures: structures, keys: keys,
                                tempoInMix: tempo, grids: grids)
            document = attempt
        }
        if document.clips.contains(where: { $0.automation.transitions.contains { $0.style?.usesStems ?? false } }) {
            separateForStemSwitches()
        }
        selection = [id]
    }

    // MARK: - Going through the mixes

    /// The mix the playhead is in, or else the next one after it - what S
    /// and P work on when no mix is picked.
    private func markAtPlayhead() -> PlacedMark? {
        let marks = document.placedMarks(grids).sorted { $0.start < $1.start }
        if let picked = selectedMark, let mark = marks.first(where: { $0.ref == picked }) { return mark }
        let here = playheadBeat()
        return marks.first { $0.start <= here + 0.01 && here < $0.end } ?? marks.first { $0.start > here }
    }

    /// S and ⇧S: the mix at the playhead in the next style, or the one
    /// before - a mix heard and found wanting is changed without the hand
    /// leaving the keys. Returns the style it now has.
    @discardableResult
    func cycleMixStyle(_ step: Int) -> TransitionStyle? {
        guard let mark = markAtPlayhead(), !mark.locked else { return nil }
        let all = TransitionStyle.allCases
        let current = mark.style.flatMap { all.firstIndex(of: $0) }
        let next = all[((current ?? (step > 0 ? -1 : 0)) + step + all.count) % all.count]
        selection = []
        selectedMark = mark.ref
        autoCrossfade(next)
        hint = "This mix: \(next.title). S for the next style, ⇧S for the one before, P to hear it round."
        return next
    }

    /// The stretch being played round and round, in timeline beats: a mix
    /// with a bar or two either side, while P has it on.
    private(set) var audition: ClosedRange<Double>?
    private var auditionTimer: Timer?
    /// How much is heard before and after a mix that is played round.
    static let auditionLead = 8.0

    /// P: plays the mix at the playhead round and round, from two bars
    /// before it to two bars after; P again, or Space, stops the round.
    func toggleAudition() {
        if audition != nil {
            stopAudition()
            return
        }
        guard let mark = markAtPlayhead() else {
            hint = "No mix here to play round - put the playhead on one, or before one."
            return
        }
        let range = max(0, mark.start - Self.auditionLead)...(mark.end + Self.auditionLead)
        audition = range
        seek(toBeat: range.lowerBound)
        if !isPlaying { togglePlay() }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let range = self.audition else { return }
                if !self.isPlaying {
                    self.stopAudition()
                } else if self.playheadBeat() >= range.upperBound {
                    self.seek(toBeat: range.lowerBound)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        auditionTimer = timer
        hint = "Playing this mix round. P or Space stops; S changes its style while it plays."
    }

    func stopAudition() {
        auditionTimer?.invalidate()
        auditionTimer = nil
        audition = nil
    }

    /// Pastes what was copied with its start at the playhead, on the grid's
    /// nearest line, on the lane of the selected clip - or the lane it was
    /// copied from - if there is room. The playhead moves to the end of what
    /// was pasted while the mix is stopped, so pasting again carries on from
    /// there.
    func pasteClipboard() {
        guard let board = clipboard else { return }
        let step = Double(snapStep)
        let beat = max(0, (playheadBeat() / step).rounded() * step)
        let lane = selection.first.flatMap { id in document.clips.first { $0.id == id }?.lane }
        let grids = grids
        var added: UUID?
        perform { added = try $0.paste(board, atBeat: beat, lane: lane, grids: grids) }
        guard let added, document.clips.contains(where: { $0.id == added }) else { return }
        rangeSelection = nil
        selection = [added]
        tool = .clips
        if !isPlaying { seek(toBeat: beat + board.length) }
    }

    /// Repeats the marked stretch right after itself and marks the copy, so
    /// doing it again adds another.
    func duplicateRange() {
        guard let range = activeRange else { return }
        let grids = grids
        var added: UUID?
        perform { added = try $0.duplicateRange(range, grids: grids) }
        guard let added, document.clips.contains(where: { $0.id == added }) else { return }
        selection = [added]
        rangeSelection = ClipRange(clip: added, start: range.end, end: range.end + range.length)
    }

    /// Splits the clip at both ends of the marked stretch and selects the
    /// piece between them.
    func splitAtRange() {
        guard let range = activeRange else { return }
        let grids = grids
        var piece: UUID?
        perform { piece = try $0.isolate(range, grids: grids) }
        guard let piece, document.clips.contains(where: { $0.id == piece }) else { return }
        selection = [piece]
        rangeSelection = nil
    }

    func cropToRange() {
        guard let range = activeRange else { return }
        let grids = grids
        perform { try $0.cropToRange(range, grids: grids) }
        rangeSelection = nil
    }

    /// A filter sweep over the intro or outro of the selected clips
    /// (RangeEdit.swift), and the tool switched to that filter so its lane
    /// shows what was written.
    func applyFilterSweep(_ sweep: FilterSweep, side: ClipSide, beats: Int) {
        let ids = selection
        guard !ids.isEmpty else { return }
        let grids = grids
        perform { document in
            for id in ids {
                try document.applyFilterSweep(id, sweep: sweep, side: side, beats: beats, grids: grids)
            }
        }
        tool = sweep == .highPass ? .highPass : .lowPass
    }

    func deleteSelection() {
        if activeRange != nil { return deleteRange() }
        let ids = selection
        guard !ids.isEmpty else { return }
        let grids = grids
        perform { $0.removeClips(ids, grids: grids) }
        selection = []
    }

    func splitSelection(atBeat beat: Double) {
        if activeRange != nil { return splitAtRange() }
        let ids = selection
        perform { document in
            for id in ids {
                guard let clip = document.clips.first(where: { $0.id == id }),
                      let shape = document.geometry(clip, grids), shape.contains(beat) else { continue }
                try document.splitClip(id, at: beat, grids: grids)
            }
        }
    }

    func duplicateSelection() {
        if activeRange != nil { return duplicateRange() }
        let ids = selection
        var copies: Set<UUID> = []
        perform { document in
            for id in ids { copies.insert(try document.duplicateClip(id, grids: grids)) }
        }
        if !copies.isEmpty { selection = copies }
    }

    func toggleLoopSelection() {
        let ids = selection
        perform { document in
            for id in ids {
                let looping = document.clips.first { $0.id == id }?.looping ?? false
                document.setLooping(id, !looping)
            }
        }
    }

    /// M: mutes the selected clips - or, with one clip picked on a stem row
    /// (`selectedPart`), only that stem; the clip's own row is the sum.
    func toggleMuteSelection() {
        let ids = selection
        if ids.count == 1, let id = ids.first, let part = selectedPart {
            perform { document in
                let muted = document.clips.first { $0.id == id }?.parts[part].muted ?? false
                document.setPartMuted(id, part, !muted)
            }
            return
        }
        perform { document in
            for id in ids {
                let muted = document.clips.first { $0.id == id }?.muted ?? false
                document.setMuted(id, !muted)
            }
        }
    }

    /// Moves the selected clips by whole beats; one undo step per call. A
    /// nudge that cannot happen does nothing - no alert, and no alert sound
    /// either (see SilentResponder).
    func nudgeSelection(byBeats beats: Double) {
        let ids = selection
        guard !ids.isEmpty else { return }
        let grids = grids
        let before = document
        perform(quiet: true) { try $0.nudgeClips(ids, by: beats, grids: grids) }
        if document != before { remix(ids, from: before) }
    }

    /// Deletes the automation selected on the timeline; one undo step.
    func deleteAutomation(_ selection: AutomationSelection) {
        perform { $0.deleteAutomation(selection) }
    }

    /// Deletes the automation drawn on the selected clips and keeps the
    /// clips, and their selection; one undo step.
    func deleteSelectionAutomation() {
        let ids = selection
        guard !ids.isEmpty else { return }
        perform { try $0.removeAutomation(onClips: ids) }
    }

    /// Writes a transition over the overlaps of the selected clips, or over
    /// every transition in the mix when nothing is selected. One undo step.
    /// A style given here becomes the one ⇧⌘X applies next.
    /// With a transition bar picked, it writes into that bar alone.
    func autoCrossfade(_ style: TransitionStyle? = nil) {
        if let style { transitionStyle = style }
        let chosen = transitionStyle
        let grids = grids
        if let mark = selectedMark {
            perform { try $0.apply(.preset(chosen), toMark: mark, grids: grids) }
            if chosen.usesStems { separateForStemSwitches() }
            return
        }
        // Stretches marked by hand: the transition goes exactly there.
        if !activeRanges.isEmpty {
            applyTransitionToRanges(.preset(chosen))
            return
        }
        let ids = selection.isEmpty ? nil : selection
        perform { try $0.autoCrossfade(ids, style: chosen, grids: grids) }
        // A bass swap moves the bass stems, so its songs are separated.
        if chosen.usesStems { separateForStemSwitches() }
    }

    // MARK: - Transition bars

    /// Draws a transition bar and writes the current style there; it is
    /// picked afterwards.
    func addMark(from start: Double, to end: Double) {
        let style = transitionStyle
        let grids = grids
        var added: MarkRef?
        perform { added = try $0.addMark(from: start, to: end, style: style, grids: grids) }
        if style.usesStems { separateForStemSwitches() }
        if let added {
            selection = []
            selectedMark = added
        }
    }

    /// One step of a drag on a bar - recorded by `beginGesture`, as every
    /// drag is. Returns where the bar is now; nil when this step was refused
    /// and the bar stayed where it was.
    func moveMark(_ ref: MarkRef, from start: Double, to end: Double) -> MarkRef? {
        let style = transitionStyle
        let grids = grids
        var moved: MarkRef?
        perform(undoable: false, quiet: true) {
            moved = try $0.moveMark(ref, from: start, to: end, currentStyle: style, grids: grids)
        }
        if let moved, selectedMark == ref { selectedMark = moved }
        return moved
    }

    /// Writes a style or custom moves into the picked bar. One undo step.
    func applyToSelectedMark(_ choice: TransitionChoice) {
        guard let mark = selectedMark else { return }
        if case .preset(let style) = choice { transitionStyle = style }
        let grids = grids
        perform { try $0.apply(choice, toMark: mark, grids: grids) }
        if case .preset(let style) = choice, style.usesStems { separateForStemSwitches() }
    }

    func removeSelectedMark() {
        guard let mark = selectedMark else { return }
        let grids = grids
        perform { try $0.removeMark(mark, grids: grids) }
    }

    // MARK: - Lanes

    func toggleLaneMute(_ lane: Int) {
        perform { $0.lanes[lane].muted.toggle() }
    }

    func toggleLaneSolo(_ lane: Int) {
        perform { $0.lanes[lane].solo.toggle() }
    }

    /// A lane's stem switched off or on, for every clip on the lane.
    func toggleStemMute(_ lane: Int, _ stem: Stem) {
        perform { $0.lanes[lane].mutedStems.formSymmetricDifference([stem]) }
        separateForStemSwitches()
    }

    /// The knob picked in the lane headers, lit there. View state.
    var selectedKnob: KnobPick?

    /// Picks one of a lane's knobs, and shows the lane of curves it
    /// turns: the timeline goes to the knob's own tool - LPF, HPF, Pan or
    /// Volume - where that curve is drawn on every clip. The one-knob
    /// filter shows the filter it is turned to, or the one already showing.
    ///
    /// `clicked`: a click rather than a turn. A click on the knob whose
    /// curves are showing puts them away again, as a second click on a
    /// stem's button does its row. A turn leaves the timeline as it is -
    /// the knob is heard, and the tracks go on being moved and cut -
    /// except while Rec is on, when the turn is being written into those
    /// curves and they come up to show it.
    func pickKnob(slot: Int, state: KnobState, clicked: Bool) {
        guard clicked || isRecording else { return }
        let wanted: TimelineTool = switch state.function {
        case .lowPass: .lowPass
        case .highPass: .highPass
        case .pan: .pan
        case .volume: .volume
        case .filter: tool == .lowPass || tool == .highPass ? tool : (state.value > 64 ? .highPass : .lowPass)
        }
        if clicked, selectedKnob == .lane(slot: slot), tool == wanted {
            tool = .clips
            return
        }
        selectedKnob = .lane(slot: slot)
        if tool != wanted { tool = wanted }
    }

    /// The side pane's Show switches: brings a lane of curves - volume,
    /// pan, a filter - up on every clip, or puts it away again when it is
    /// the one showing, which leaves the clips as they are moved and cut.
    func toggleShownCurves(_ wanted: TimelineTool) {
        tool = tool == wanted ? .clips : wanted
    }

    /// Picks a lane's stem knob, and shows that stem's row under the lane's
    /// clips: the lane is opened to its stems, the stem's row is among
    /// them, and the timeline is in the clip tool, where a stem's row is
    /// its level lane.
    func pickStemKnob(lane: Int, _ stem: Stem) {
        selectedKnob = .stem(lane: lane, stem)
        if !shownStems.contains(stem) { shownStems = Stem.allCases.filter { shownStems.contains($0) || $0 == stem } }
        if !expandedLanes.contains(lane) { setLaneExpanded(lane, true) }
        if tool != .clips { tool = .clips }
    }

    /// Sets the level of a lane's stem, for every clip on the lane. Not an
    /// undo step of its own: a turn of the knob is one, begun with
    /// `beginGesture`.
    func setStemGain(_ lane: Int, _ stem: Stem, dB: Double) {
        perform(undoable: false) { $0.lanes[lane].setStemGain(stem, dB) }
    }

    /// After a turn of a stem knob: the lane's songs are separated if the
    /// levels now need their stems.
    func endStemGain() { separateForStemSwitches() }

    /// A lane's stem soloed or let go of. Across the mix, as a lane's solo
    /// is: while any stem is soloed, only soloed stems are heard.
    func toggleStemSolo(_ lane: Int, _ stem: Stem) {
        perform { $0.lanes[lane].soloStems.formSymmetricDifference([stem]) }
        separateForStemSwitches()
    }

    /// Puts a stem preset on the intro or outro of the selected clips,
    /// `beats` long (StemPresets.swift). One undo step. The preset is stem
    /// automation, so the songs are separated if they never were, and the
    /// clips' lanes are opened to their stem rows, where it shows.
    func applyStemPreset(_ preset: StemPreset, side: ClipSide, beats: Int) {
        let ids = selection
        guard !ids.isEmpty else { return }
        perform { document in
            for id in ids {
                try document.applyStemPreset(id, preset: preset, side: side, beats: beats, grids: grids)
            }
        }
        separateForStemSwitches()
        guard preset != .full else { return }
        let lanes = Set(document.clips.filter { ids.contains($0.id) && $0.parts.hasAutomation }.map(\.lane))
        let part = selectedPart
        for lane in lanes where !expandedLanes.contains(lane) { setLaneExpanded(lane, true) }
        selectedPart = part
    }

    /// The songs the stem switches now need apart and that never were: a
    /// switch is asked for like a click in a stem row, so it separates. A
    /// lane silenced as a whole needs no stems and starts nothing.
    private func separateForStemSwitches() {
        let document = document
        // In the order the songs play: the stems the mix needs first are
        // ready first, and twenty songs dropped at once do not all wait on
        // whichever the set happened to hand over.
        let grids = grids
        var seen = Set<UUID>()
        let needed = document.clips
            .filter { !$0.muted && document.playedParts($0).playsStems && !library.hasStems($0.trackID) }
            .sorted { (document.geometry($0, grids)?.start ?? 0) < (document.geometry($1, grids)?.start ?? 0) }
            .map(\.trackID)
            .filter { seen.insert($0).inserted }
        if !needed.isEmpty { library.separate(needed) }
    }

    /// Mute and solo resolved into the renderer's lane mask: a lane is heard
    /// when it is not muted and either nothing is soloed or it is.
    var laneMask: Int {
        let anySolo = document.lanes.contains { $0.solo }
        var mask = 0
        for (lane, state) in document.lanes.enumerated() where !state.muted && (!anySolo || state.solo) {
            mask |= 1 << lane
        }
        return mask
    }

    // MARK: - Live

    /// The live set's rows, top to bottom: empty lanes at the bottom (see
    /// LiveSet.compacted). Not saved, like the set.
    private(set) var liveOrder = Array(0..<Clip.defaultLanes)

    /// The lanes top to bottom: in order in a mix, the live set's own order
    /// in a live set.
    var laneOrder: [Int] { isLive ? liveOrder : Array(document.lanes.indices) }

    /// After the number of lanes changed - added, removed, undone, a mix
    /// opened: the live order keeps the lanes it had, in its order, and
    /// gets the new ones at the bottom; a lane that is gone is folded no
    /// more.
    private func fitLaneOrder() {
        let lanes = document.lanes.indices
        liveOrder = liveOrder.filter { lanes.contains($0) }
        liveOrder += lanes.filter { !liveOrder.contains($0) }
        expandedLanes = expandedLanes.filter { lanes.contains($0) }
        collapsedLanes = collapsedLanes.filter { lanes.contains($0) }
    }

    /// "+ Lane": an empty lane under the others, one undo step.
    func addLane() {
        perform { try $0.addLane() }
    }

    /// Takes an empty lane away; the ones under it move up. Its place in the
    /// live order and its fold go with it, and those under it move up there
    /// too.
    func removeLane(_ lane: Int) {
        let before = document.lanes.count
        let order = liveOrder
        let expanded = expandedLanes
        let collapsed = collapsedLanes
        perform { try $0.removeLane(lane) }
        guard document.lanes.count < before else { return }
        liveOrder = order.filter { $0 != lane }.map { $0 > lane ? $0 - 1 : $0 }
        expandedLanes = Set(expanded.filter { $0 != lane }.map { $0 > lane ? $0 - 1 : $0 })
        collapsedLanes = Set(collapsed.filter { $0 != lane }.map { $0 > lane ? $0 - 1 : $0 })
    }

    var liveSubtitle: String {
        let count = document.clips.count
        return "\(count) of \(LiveSet.clipLimit) clips"
    }

    /// The track Auto would take now, for the library's "Next" readout and
    /// for Auto itself.
    func autoNext(order: [UUID]) -> UUID? {
        let library = library
        return LiveSet.autoNext(order: order, lastAdded: lastAdded, inSet: usedTracks,
                                hasGrid: { library.grid(for: $0) != nil })
    }

    /// Auto's turn on the live timer. Not while a mouse button is down, like
    /// letting go: a track dropping in under a drag would be a surprise.
    /// The added clip is not selected - the user's selection stays theirs.
    private func autoTick() {
        // The next track's audio, ready before Auto needs it.
        if autoOn, let next = autoNext(order: library.visibleOrder) { library.prepare([next]) }
        guard autoOn, NSEvent.pressedMouseButtons == 0,
              LiveSet.needsAuto(document, playhead: playheadBeat(), grids: grids) else { return }
        guard let next = autoNext(order: library.visibleOrder), let grid = library.grid(for: next) else {
            autoOn = false
            message = "Auto reached the end of the list."
            return
        }
        let before = document
        let grids = grids
        perform { try $0.addClip(trackID: next, grid: grid, beatmix: LiveSet.autoBeatmix, grids: grids, stepTempo: true) }
        // A track that cannot go in would be tried four times a second.
        if document == before { autoOn = false }
    }

    /// Lets go of the clips that have played. Not while a mouse button is
    /// down: a drag works out where a clip goes from where it started, and
    /// would put it back on the old beats.
    private func pruneLive() {
        guard isLive, NSEvent.pressedMouseButtons == 0 else { return }
        switch LiveSet.pruned(document, playhead: playheadBeat(), playing: isPlaying, grids: grids) {
        case .unchanged:
            return
        case .rebased(let next, let shift):
            document = next
            liveShift += shift
        case .emptied(let empty):
            document = empty
            engine.seek(toFrame: 0)
        }
        // The undo steps hold the set on its old beats; one of them put back
        // would move the clock under the playhead.
        history.clear()
        refreshUndo()
        selection = selection.filter { id in document.clips.contains { $0.id == id } }
        rebuild()
    }

    // MARK: - Engine

    /// The grid each song of the mix had when its clips were last placed
    /// against it: what `gridChanged` compares a new one with.
    private var gridStamps: [UUID: GridStamp] = [:]

    /// A track's grid may have changed - an analysis finished, a correction
    /// was made. Its clips are kept where they were (GridRebase.swift);
    /// called before the mix is built again.
    func gridChanged(_ id: UUID) {
        guard let grid = library.grid(for: id) else { return }
        let stamp = GridStamp(grid)
        if let old = gridStamps[id], old != stamp, document.clips.contains(where: { $0.trackID == id }) {
            perform(undoable: false, quiet: true) { $0.rebase(track: id, from: old, to: grid) }
        }
        gridStamps[id] = stamp
    }

    func rebuild() {
        // The grids the clips now stand on, for the songs not yet noted.
        for id in Set(document.clips.map(\.trackID)) where gridStamps[id] == nil {
            if let grid = library.grid(for: id) { gridStamps[id] = GridStamp(grid) }
        }
        let document = document
        let grids = grids
        let library = library
        let gain = clipGain()
        engine.install { generation in
            RenderPlan(document: document, grids: grids, audio: { library.audio(for: $0) }, generation: generation,
                       gainDB: gain, shiftedAudio: { library.audio(for: $0, pitch: $1) },
                       stemAudio: { library.stems(for: $0, pitch: $1) })
        }
        engine.setLaneMask(laneMask)
        plan = engine.currentPlan
        // A track whose audio the cache's size limit took is silent in this
        // plan; it is decoded now, and the mix rebuilt when it is there.
        // Earliest clips first: they are the ones heard first.
        let missing = document.clips.sorted { $0.anchorBeat < $1.anchorBeat }.map(\.trackID)
            .filter { library.audio(for: $0) == nil }
        if !missing.isEmpty { library.prepare(missing) }
        // Pitch shifts likewise; such a clip plays unshifted until its shift is
        // rendered. Called with none too: that is how a shift stepped past
        // or back to 0 is dropped from the queue.
        let ordered = document.clips.sorted { $0.anchorBeat < $1.anchorBeat }
        let shifts = ordered
            .filter { !$0.pitch.isNone }
            .map { Library.ShiftKey(track: $0.trackID, pitch: $0.pitch) }
            .filter { library.audio(for: $0.track, pitch: $0.pitch) == nil }
        // Stems likewise, decoded or shifted - but only of songs that are
        // separated: separating is asked for, clip by clip, and a song whose
        // stems were deleted stays without them. Such a clip plays the whole
        // song; a bounce separates what it needs (prepareAudio).
        let stems = ordered
            .filter { document.playedParts($0).playsStems && library.hasStems($0.trackID) }
            .map { Library.ShiftKey(track: $0.trackID, pitch: $0.pitch, stems: true) }
            .filter { library.stems(for: $0.track, pitch: $0.pitch) == nil }
        library.prepareShifts(shifts + stems)
        prepareExpandedStems()
        prepareSections()
    }

    /// Every track the mix plays, decoded, every pitch shift rendered and
    /// every clip's stems ready - a bounce has no second chance at a clip
    /// whose audio arrives late. False,
    /// with a message, if one cannot be.
    func prepareAudio() async -> Bool {
        let ids = Set(document.clips.filter { !$0.muted }.map(\.trackID))
        let missing = await library.ready(ids)
        guard missing.isEmpty else {
            let names = missing.compactMap { library.track($0)?.displayName }.sorted()
            message = "Not bounced: the audio of \(names.joined(separator: ", ")) could not be decoded."
            return false
        }
        let shifts = Set(document.clips.filter { !$0.muted && !$0.pitch.isNone }
            .map { Library.ShiftKey(track: $0.trackID, pitch: $0.pitch) })
        let unshifted = await library.readyShifts(shifts)
        guard unshifted.isEmpty else {
            let names = Set(unshifted.compactMap { library.track($0.track)?.displayName }).sorted()
            message = "Not bounced: the pitch shift of \(names.joined(separator: ", ")) could not be rendered."
            return false
        }
        let document = document
        let stemClips = document.clips.filter { !$0.muted && document.playedParts($0).playsStems }
        let unseparated = await library.readySeparations(Set(stemClips.map(\.trackID)))
        guard unseparated.isEmpty else {
            let names = unseparated.compactMap { library.track($0)?.displayName }.sorted()
            message = "Not bounced: the stems of \(names.joined(separator: ", ")) could not be separated."
            return false
        }
        let stems = Set(stemClips.map { Library.ShiftKey(track: $0.trackID, pitch: $0.pitch, stems: true) })
        let unprepared = await library.readyShifts(stems)
        guard unprepared.isEmpty else {
            let names = Set(unprepared.compactMap { library.track($0.track)?.displayName }).sorted()
            message = "Not bounced: the stems of \(names.joined(separator: ", ")) could not be prepared."
            return false
        }
        return true
    }

    /// Before the working directory closes: both engines stop and the plan
    /// goes, so nothing keeps mapped audio from that folder in use.
    func shutdown() {
        liveTimer?.invalidate()
        liveTimer = nil
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        defaultsObserver = nil
        engine.shutdown()
        preview.shutdown()
        filePreviews = []
        FilePreview.keepOnly(partner?.filePreviews.map(\.id) ?? [])
        plan = nil
    }

    // MARK: - Transport

    var isPlaying: Bool { engine.isPlaying }

    /// Notes an overload and says whether the lamp should be lit. It holds
    /// for a second, so a single clipped block is still seen.
    func overloadLamp(_ overloaded: Bool) -> Bool {
        let now = Date()
        if overloaded { lastOverload = now }
        return now.timeIntervalSince(lastOverload) < 1
    }

    func togglePlay() {
        if engine.isPlaying {
            engine.pause()
        } else {
            // One output, one set playing. A running live set is never
            // stopped from the mix's tab; the live set takes over from a
            // mix that was only being listened to.
            if let partner, partner.isPlaying {
                guard isLive else {
                    message = "The live set is playing. Stop it in the Live tab before playing the mix."
                    return
                }
                partner.engine.pause()
            }
            // One transport at a time: the mix takes over from the browser -
            // unless auditioning has an output of its own (see AudioRouting).
            if !AudioDevices.shared.isSplit {
                preview.stop()
                partner?.preview.stop()
                pendingAudition = nil
                partner?.pendingAudition = nil
            }
            engine.play()
        }
    }

    /// The beatgrid editor's Play: the timeline stops, in this tab and the
    /// other - the editor is where the ear is now. Unlike an audition in
    /// the library, a split output makes no exception.
    func pauseForEditorPreview() {
        engine.pause()
        partner?.engine.pause()
        partner?.preview.stop()
    }

    /// The live set, when it is playing: nothing else may reach the output.
    private var livePlaying: Bool {
        (isLive && isPlaying) || (partner?.isLive == true && partner?.isPlaying == true)
    }

    /// Auditions a library track and pauses the mix while it does; the mix
    /// keeps its position, so Space picks it up where it was.
    ///
    /// With an audition output of its own (AudioRouting) it is the cue: the
    /// mix and the live set play on, and an audition is allowed over a live
    /// set.
    func audition(_ trackID: UUID, fromSeconds seconds: Double = 0) {
        let cue = AudioDevices.shared.isSplit
        // Without a headphone cue an audition would be heard in the set, and
        // pausing for it would stop the set.
        guard cue || !livePlaying else {
            preview.stop()
            pendingAudition = nil
            message = "The live set is playing - an audition would be heard in it."
            return
        }
        guard let audio = library.audio(for: trackID) else {
            // Carrying on with the track before it would be worse than a
            // moment's silence. Its audio is decoded first; only the latest
            // request plays when it arrives.
            preview.stop()
            pendingAudition = trackID
            library.whenReady(trackID) { [weak self] audio in
                guard let self, self.pendingAudition == trackID else { return }
                self.pendingAudition = nil
                if audio != nil { self.audition(trackID, fromSeconds: seconds) }
            }
            return
        }
        pendingAudition = nil
        startPreview(audio, id: trackID, fromSeconds: seconds)
    }

    /// The tail of every audition: the mix pauses unless auditioning has an
    /// output of its own, and only one preview plays.
    private func startPreview(_ audio: AudioFrames, id: UUID, fromSeconds seconds: Double) {
        if !AudioDevices.shared.isSplit {
            engine.pause()
            partner?.engine.pause()
        }
        partner?.preview.stop()
        preview.play(audio, track: id, fromSeconds: seconds)
    }

    /// Songs auditioned from a file outside the library - Apple Music's -
    /// by their preview id: the last few, so stepping back and forth through
    /// a playlist does not decode the same song twice.
    @ObservationIgnored private var filePreviews: [(id: UUID, audio: AudioFrames)] = []

    /// Auditions a song that is not in the library, straight from its file:
    /// decoded into a temporary file of its own (FilePreview), never into
    /// the library or its cache. Silence for the moment the decode takes;
    /// only the latest request plays.
    func auditionFile(_ url: URL, id: UUID, fromSeconds seconds: Double = 0) {
        let cue = AudioDevices.shared.isSplit
        guard cue || !livePlaying else {
            preview.stop()
            pendingAudition = nil
            message = "The live set is playing - an audition would be heard in it."
            return
        }
        if let held = filePreviews.first(where: { $0.id == id }) {
            pendingAudition = nil
            startPreview(held.audio, id: id, fromSeconds: seconds)
            return
        }
        preview.stop()
        pendingAudition = id
        Task.detached(priority: .userInitiated) {
            let decoded = Result { try FilePreview.decode(url, id: id) }
            await MainActor.run { [weak self] in
                guard let self, self.pendingAudition == id else { return }
                self.pendingAudition = nil
                switch decoded {
                case .success(let audio):
                    self.filePreviews = Array((self.filePreviews.filter { $0.id != id } + [(id, audio)]).suffix(3))
                    FilePreview.keepOnly(self.filePreviews.map(\.id) + (self.partner?.filePreviews.map(\.id) ?? []))
                    self.startPreview(audio, id: id, fromSeconds: seconds)
                case .failure:
                    self.message = "“\(url.deletingPathExtension().lastPathComponent)” could not be read."
                }
            }
        }
    }

    /// Where the playhead is, in beats - read from the engine's own frame
    /// counter, converted with the map the engine is playing.
    func playheadBeat() -> Double {
        tempo.beat(atSeconds: Double(engine.positionFrame) / AudioFrames.sampleRate)
    }

    func seek(toBeat beat: Double) {
        let seconds = tempo.seconds(atBeat: max(0, beat))
        engine.seek(toFrame: Int((seconds * AudioFrames.sampleRate).rounded()))
    }

    // MARK: - Files

    /// Reads the Mixes folder again: `.ultramix` only, no subfolders, no
    /// hidden files, most recently changed first. A folder that cannot be
    /// read lists nothing rather than failing.
    func refreshMixFiles() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        let found = (try? FileManager.default.contentsOfDirectory(
            at: library.workspace.mixes, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        let dated = found.compactMap { url -> (URL, Date)? in
            guard url.pathExtension == MixDocument.fileExtension,
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast)
        }
        let sorted = dated.sorted { $0.1 > $1.1 }.map(\.0)
        if sorted != mixFiles { mixFiles = sorted }
    }

    func newMix() {
        engine.pause()
        document = MixDocument(laneCount: isLive ? Clip.defaultLanes : Clip.newMixLanes)
        fileURL = nil
        isDirty = false
        selection = []
        history.clear()
        refreshUndo()
        engine.seek(toFrame: 0)
        rebuild()
        refreshMixFiles()
        clearRecovery()
    }

    func open(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            var loaded = try MixDocument.load(from: Data(contentsOf: url))
            for reference in loaded.tracks { library.adopt(reference) }
            // A song whose grid was read again since the mix was saved: its
            // clips stay where they were put (GridRebase.swift).
            var rebased = false
            for reference in loaded.tracks {
                guard let stamp = reference.grid, let grid = library.grid(for: reference.id) else { continue }
                if loaded.rebase(track: reference.id, from: stamp, to: grid) { rebased = true }
            }
            engine.pause()
            document = loaded
            fileURL = url
            isDirty = rebased
            gridStamps = [:]
            selection = []
            history.clear()
            refreshUndo()
            engine.seek(toFrame: 0)
            rebuild()
            refreshMixFiles()
            clearRecovery()
        } catch {
            message = "\(url.lastPathComponent) could not be opened: \(error.localizedDescription)"
        }
    }

    func save(to url: URL) {
        var stored = document
        let used = Set(document.clips.map(\.trackID))
        stored.tracks = used.compactMap { library.reference(for: $0) }.sorted { $0.path < $1.path }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            try stored.write(to: url)
            document.tracks = stored.tracks
            fileURL = url
            isDirty = false
            refreshMixFiles()
            clearRecovery()
        } catch {
            message = "The mix could not be saved: \(error.localizedDescription)"
        }
    }

    // MARK: - Autosave

    //
    // See MixRecovery.swift. The autosave is there only while the mix has
    // unsaved changes; every way of answering for them - Save, New, Open, a
    // quit that asked - takes it away.

    private var recoveryURL: URL { MixRecovery.url(in: library.workspace.root) }

    /// Writes the unsaved mix beside the library, if it has changed since
    /// it was last written there. Called every `MixRecovery.interval`.
    func autosave() {
        guard !isLive, isDirty, document != autosaved else { return }
        var stored = document
        let used = Set(document.clips.map(\.trackID))
        stored.tracks = used.compactMap { library.reference(for: $0) }.sorted { $0.path < $1.path }
        let recovery = MixRecovery(original: MixRecovery.name(for: fileURL, mixes: library.workspace.mixes),
                                   savedAt: Date().timeIntervalSince1970, mix: stored)
        do {
            let data = try recovery.fileData()
            try SafeWrite.replace(recoveryURL) { try data.write(to: $0) }
            autosaved = document
        } catch {
            // Said nothing of: it is tried again in half a minute, and a
            // message every time would be worse than the risk it names.
        }
    }

    /// Takes the autosave away: its changes are saved, or were let go of.
    func clearRecovery() {
        guard !isLive else { return }
        autosaved = nil
        try? FileManager.default.removeItem(at: recoveryURL)
    }

    /// The autosave a session left that ended without an answer - a crash,
    /// a power cut, a drive pulled. Nil when there is none to read.
    func pendingRecovery() -> MixRecovery? {
        guard !isLive, let data = try? Data(contentsOf: recoveryURL) else { return nil }
        return try? MixRecovery.load(from: data)
    }

    /// Opens an autosave as the mix, unsaved: under the name of the mix it
    /// belongs to when that is still in the Mixes folder, so Save goes
    /// there; as an untitled mix otherwise.
    func restore(_ recovery: MixRecovery) {
        for reference in recovery.mix.tracks { library.adopt(reference) }
        engine.pause()
        document = recovery.mix
        // A mix outside the working directory needs the user's pick again
        // before the sandbox lets it be written: Save As asks for it.
        let inMixes = recovery.original.map { !$0.hasPrefix("/") } ?? false
        let original = inMixes ? MixRecovery.file(named: recovery.original, mixes: library.workspace.mixes) : nil
        fileURL = original.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        isDirty = true
        selection = []
        history.clear()
        refreshUndo()
        engine.seek(toFrame: 0)
        rebuild()
        refreshMixFiles()
        autosaved = document
    }

    // MARK: - What fits

    /// The record a track from the library would be mixed out of - the one
    /// playing at the playhead, or the one the mix ends on - as it plays:
    /// its tempo there and its key with the clip's shift. What the
    /// library's Fits the Mix goes by (MixMatch.swift); nil for an empty mix.
    var mixReference: MixMatch.Reference? {
        let grids = grids
        guard let out = document.outgoing(atBeat: playheadBeat(), grids: grids) else { return nil }
        let clip = document.clips[out.index]
        guard let track = library.track(clip.trackID) else { return nil }
        let master = document.masterLocked ? document.masterBPM : nil
        guard let bpm = master ?? clip.targetBPM ?? track.bpm else { return nil }
        return MixMatch.Reference(bpm: bpm, key: track.key.map { $0.key.transposed(by: clip.keyShift) })
    }

    // MARK: - Bounce

    /// A plan of the bounce's own - its stretch memos must not be shared with
    /// the audio thread's.
    func bouncePlan() -> RenderPlan {
        let library = library
        return RenderPlan(document: document, grids: grids, audio: { library.audio(for: $0) }, generation: -1,
                          gainDB: clipGain(), shiftedAudio: { library.audio(for: $0, pitch: $1) },
                          stemAudio: { library.stems(for: $0, pitch: $1) })
    }

    /// The gain each clip plays with: its own, or - with a loudness target
    /// on - the gain bringing it to the target with its own as an offset
    /// (ClipLoudness.effectiveGainDB). The mix's stored gains never change.
    private func clipGain() -> (Clip) -> Double {
        guard let target = loudnessTarget else { return { $0.gainDB } }
        let grids = grids
        let profiles = library.loudness
        return { clip in
            guard let grid = grids(clip.trackID) else { return clip.gainDB }
            return ClipLoudness.effectiveGainDB(clip, grid: grid, profile: profiles[clip.trackID], target: target)
        }
    }
}

/// A knob in a lane's header: one of its two, by slot, or a stem's.
enum KnobPick: Equatable {
    case lane(slot: Int)
    case stem(lane: Int, Stem)
}
