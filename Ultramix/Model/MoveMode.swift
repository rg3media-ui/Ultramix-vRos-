//
//  MoveMode.swift
//  Ultramix
//
//  What dragging a clip snaps to: a bar, half a bar, a beat, an eighth or a
//  sixteenth note, no grid at all, or dragging does not move clips. The arrow
//  keys still move a beat at a time whatever is chosen; the mode is about the
//  mouse. ⌘ held while dragging moves freely, whatever is chosen.
//

import Foundation

nonisolated enum MoveMode: String, CaseIterable, Identifiable, Sendable {
    case full, half
    /// Stored as "beat". Until 2026-12 this was the finest there was and was
    /// called Free, stored as "free"; a Mac that had it picked gets Beat.
    case beat
    case eighth, sixteenth
    /// No grid: the clip goes where the hand puts it. Stored as "loose", so
    /// the old "free" - which was a beat - is not taken for it.
    case free = "loose"
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .free: "Free"
        case .sixteenth: "1/16"
        case .eighth: "1/8"
        case .beat: "Beat"
        case .half: "Half Bar"
        case .full: "Bar"
        }
    }

    /// The step a dragged clip's bar one lands on, in beats: 0 for no grid,
    /// nil when dragging does not move clips.
    var step: Double? {
        switch self {
        case .off: nil
        case .free: 0
        case .sixteenth: 0.25
        case .eighth: 0.5
        case .beat: 1
        case .half: Double(Clip.beatsPerBar / 2)
        case .full: Double(Clip.beatsPerBar)
        }
    }

    var help: String {
        switch self {
        case .off: "Dragging does not move clips"
        case .free: "Dragged clips go exactly where you let go, on no grid"
        case .sixteenth: "Dragged clips land on every sixteenth note - a quarter of a beat"
        case .eighth: "Dragged clips land on every eighth note - half a beat"
        case .beat: "Dragged clips land on any beat"
        case .half: "Dragged clips land on every half bar"
        case .full: "Dragged clips land on bar lines"
        }
    }

    static let storageKey = "moveMode"

    /// The mode chosen last on this Mac; Bar, as dragging always was,
    /// until one has been chosen.
    static var current: MoveMode {
        get { read(UserDefaults.standard.string(forKey: storageKey)) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: storageKey) }
    }

    /// A stored mode, read as what it meant when it was stored.
    static func read(_ stored: String?) -> MoveMode {
        switch stored {
        case nil: .full
        case "free": .beat
        case let raw?: MoveMode(rawValue: raw) ?? .full
        }
    }
}
