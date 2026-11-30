//
//  StemFocus.swift
//  Ultramix
//
//  Stem Focus: a stem pushed up takes the room from the others, as Virtual
//  DJ's EZ Remix does. Push the vocals up and the drums, bass and the rest
//  go down with it; push the vocals and the drums up and the bass and the
//  rest go down. Pushed down, a stem only goes down itself.
//
//  A push up is a push for the others only: the stem pushed up plays at its
//  untouched level, never louder - the mix keeps its loudness and only the
//  balance changes.
//
//  It is worked out when the mix is played, not written into the mix: each
//  stem plays its own curve, and a stem that is not pushed up at that
//  moment plays it lowered by `duckPerDB` for every dB the most pushed-up
//  stem is above untouched. The points stay exactly as they were drawn -
//  moving one moves the ducking with it, and switching Focus off brings
//  back what the points alone say. The rows draw the curves as they play,
//  so the others' lines can be seen going down.
//

import Foundation

nonisolated enum StemFocus {
    static let storageKey = "stemFocus"

    /// On until it is switched off.
    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: storageKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: storageKey) }
    }

    /// How far the other stems go down for each dB one is pushed up: +3 dB
    /// takes them down 12, and a full push (`fullPush`) mutes them.
    static let duckPerDB = 4.0
    /// A push this far - the most a stem's gain can be raised - mutes the
    /// others outright.
    static let fullPush = 12.0

    /// What a push does to the stems it ducks, in words, for the tags.
    static func othersLabel(push: Double) -> String {
        push >= fullPush ? "Others muted" : String(format: "Others %.1f dB", -duckPerDB * push)
    }
    /// Less than this above untouched is not a push.
    static let threshold = 0.1
    /// The finest the ducking follows a curve between its points, in beats.
    static let step = 0.25
}

nonisolated extension ClipParts {
    /// The stems as they play under Stem Focus (see the top of this file):
    /// the ones a pushed-up stem ducks get a volume curve that is their own
    /// lowered by the ducking; the others are as they are. Muted stems push
    /// nothing. Unchanged when no stem is pushed up anywhere.
    func focused() -> ClipParts {
        let rest = AutomationKind.volume.restValue
        let curves = Stem.allCases.map { AutomationCurve(kind: .volume, automation: self[$0].automation) }
        // A stem is pushed up by its points above untouched, by its gain
        // above 0 dB - the inspector's Gain + on a stem row - or both.
        func lift(_ stem: Stem) -> Double { self[stem].muted ? 0 : max(0, self[stem].gainDB) }
        let pushers = Stem.allCases.filter { stem in
            !self[stem].muted && (lift(stem) > StemFocus.threshold
                || curves[stem.rawValue].points.contains { $0.value > rest + StemFocus.threshold })
        }
        guard !pushers.isEmpty else { return self }

        // Where the curves turn, and enough in between that the ducking -
        // the largest of the pushes - is followed where they cross. A push
        // by gain alone is the same everywhere: one point holds it.
        let turns = Array(Set(curves.flatMap { $0.points.map(\.beat) })).sorted()
        var beats: [Double] = []
        for (a, b) in zip(turns, turns.dropFirst()) {
            let steps = max(1, min(64, Int(((b - a) / StemFocus.step).rounded(.up))))
            for k in 0..<steps { beats.append(a + (b - a) * Double(k) / Double(steps)) }
        }
        beats.append(turns.last ?? 0)

        func push(_ stem: Stem, _ beat: Double) -> Double {
            self[stem].muted ? 0 : max(0, curves[stem.rawValue].value(at: beat) - rest) + lift(stem)
        }
        var result = self
        for stem in Stem.allCases {
            // Its gain never above 0 dB: a push makes the others quieter,
            // not this one louder.
            result[stem].gainDB = min(self[stem].gainDB, 0)
            var changed = false
            let nodes = beats.map { beat -> AutomationNode in
                let own = curves[stem.rawValue].value(at: beat)
                // Pushed up: untouched, not louder.
                guard push(stem, beat) <= StemFocus.threshold else {
                    if own > rest { changed = true }
                    return AutomationNode(beat: beat, value: min(own, rest))
                }
                let most = pushers.filter { $0 != stem }.map { push($0, beat) }.max() ?? 0
                guard most > StemFocus.threshold else { return AutomationNode(beat: beat, value: own) }
                changed = true
                // A full push mutes them; short of it, 4 dB down for each dB.
                let value = own <= Automation.silenceDB || most >= StemFocus.fullPush - 1e-9 ? Automation.silenceDB
                    : max(Automation.silenceDB, own - StemFocus.duckPerDB * most)
                return AutomationNode(beat: beat, value: value)
            }
            guard changed else { continue }
            // The volume as it plays; its gestures are folded into it.
            result[stem].automation.gestures.removeAll { $0.kind == .volume }
            result[stem].automation.setNodes(.volume, nodes)
        }
        return result
    }
}
