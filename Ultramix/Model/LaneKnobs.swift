//
//  LaneKnobs.swift
//  Ultramix
//
//  The three knobs in every lane header: what each does, how its value 0…127
//  turns into sound, and which MIDI Control Change turns it.
//
//  Live only: a knob acts on playback on top of the clip automation, never
//  reaches a bounce and is never saved, so the knobs start neutral at every
//  launch. Five functions per knob, picked in Settings or by right-click -
//  Filter, Volume, Pan, Low-Pass, High-Pass. A lane starts with a Filter, a
//  Volume and a Pan: the filter is one knob as on a DJ mixer - out in the middle, a
//  low-pass to the left, a high-pass to the right - and Low-Pass and
//  High-Pass are there for whoever wants the two apart. The knob shows the CC
//  value, not Hz or dB.
//
//  Every function has a neutral value at which it does *exactly* nothing -
//  gain 1, pan 1/1, the filter's wet at 0 - so a lane whose knobs rest is
//  bit-identical to one without knobs. The harness holds that.
//
//  Pure values only; the audio thread reads a packed copy (LaneKnobValues).
//

import Foundation

nonisolated enum KnobFunction: String, CaseIterable, Codable, Identifiable, Sendable {
    case lowPass = "lpf"
    case highPass = "hpf"
    case pan
    case volume
    /// Both filters on one knob: out at 64, a low-pass below it, a
    /// high-pass above. Last, so the others keep their place in every list.
    case filter

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lowPass: "Low-Pass"
        case .highPass: "High-Pass"
        case .pan: "Pan"
        case .volume: "Volume"
        case .filter: "Filter"
        }
    }

    /// Under the knob. Short, because the header has room for no more.
    var short: String {
        switch self {
        case .lowPass: "LPF"
        case .highPass: "HPF"
        case .pan: "PAN"
        case .volume: "VOL"
        case .filter: "FILTER"
        }
    }

    /// Where the knob does nothing: a low-pass wide open, a high-pass
    /// closed, pan and the one-knob filter in the middle, volume at full.
    var neutral: Int {
        switch self {
        case .lowPass: 127
        case .highPass: 0
        case .pan: 64
        case .volume: 127
        case .filter: 64
        }
    }

    /// Pan and the one-knob filter fill their arc from the middle out.
    var bipolar: Bool { self == .pan || self == .filter }

    /// Three bits in the packed atomic.
    var code: UInt64 {
        switch self {
        case .lowPass: 0
        case .highPass: 1
        case .pan: 2
        case .volume: 3
        case .filter: 4
        }
    }

    /// A code no function has - there are three bits and five functions -
    /// is read as a low-pass, which at any value the others rest at is open.
    init(code: UInt64) {
        let all: [KnobFunction] = [.lowPass, .highPass, .pan, .volume, .filter]
        let index = Int(code & 7)
        self = index < all.count ? all[index] : .lowPass
    }
}

/// One knob as the audio thread sees it.
nonisolated struct KnobState: Equatable, Sendable {
    var function: KnobFunction
    var value: Int
}

nonisolated enum LaneKnobMath {
    static let knobsPerLane = 3
    /// For every lane a mix can have, whether this one has it or not: the
    /// knobs belong to the Mac and its controller, not to a mix.
    static let slotCount = Clip.maxLanes * knobsPerLane
    /// Ten bits a knob, six knobs - two lanes - to a 64-bit word.
    static let slotsPerWord = 6
    static let valueRange = 0...127

    static func slot(lane: Int, knob: Int) -> Int { lane * knobsPerLane + knob }

    /// The lane filter position (see MixRenderer's Biquad: −1 low-pass …
    /// +1 high-pass) this knob asks for, or 0 for a knob that is not a
    /// filter. A low-pass closes from 127 (open, exactly 0) down to 0
    /// (~90 Hz); a high-pass opens from 0 (off) to 127 (~12 kHz). The
    /// one-knob filter is the position itself: exactly 0 at 64, −1 at 0,
    /// +1 at 127 - the halves are 64 and 63 steps, as pan's are.
    static func filterPosition(_ knob: KnobState) -> Double {
        let v = Double(min(max(knob.value, 0), 127))
        switch knob.function {
        case .lowPass: return AutomationKind.filterPosition(lowPass: v / 127)
        case .highPass: return AutomationKind.filterPosition(highPass: v / 127)
        case .filter:
            guard knob.value != 64 else { return 0 }
            return v < 64 ? (v - 64) / 64 : (v - 64) / 63
        case .pan, .volume: return 0
        }
    }

    /// Left and right gain factors. Volume is a squared taper - 127 is
    /// exactly 1, 64 about −12 dB, 0 silence - so the lower half of the
    /// travel is not all near-silent, as a linear one would be in dB.
    /// Pan is the automation's balance law (MixRenderer's LaneState): the
    /// middle is unity on both sides, and turning away lowers the other
    /// side only, on an equal-power curve. 64 is the middle, so the two
    /// halves are 64 and 63 steps.
    static func gains(_ knob: KnobState) -> (left: Double, right: Double) {
        let v = min(max(knob.value, 0), 127)
        switch knob.function {
        case .volume:
            let g = Double(v) / 127
            return (g * g, g * g)
        case .pan:
            // Exactly unity at the centre, not √2·cos(π/4), which rounds.
            guard v != 64 else { return (1, 1) }
            let pan = v < 64 ? Double(v - 64) / 64 : Double(v - 64) / 63
            let theta = (pan + 1) * Double.pi / 4
            return (min(1, 2.0.squareRoot() * cos(theta)), min(1, 2.0.squareRoot() * sin(theta)))
        case .lowPass, .highPass, .filter:
            return (1, 1)
        }
    }

    /// All eighteen knobs in three 64-bit words, ten bits each: the value in
    /// the low seven, the function in the next three. A lane's three knobs are
    /// always in the same word, so the audio thread reads each lane's set with
    /// one atomic load and never half an update of it.
    static func pack(_ knobs: [KnobState]) -> KnobWords {
        var words = KnobWords()
        for (index, knob) in knobs.prefix(slotCount).enumerated() {
            let bits = UInt64(min(max(knob.value, 0), 127)) | knob.function.code << 7
            let shifted = bits << UInt64((index % slotsPerWord) * 10)
            switch index / slotsPerWord {
            case 0: words.low |= shifted
            case 1: words.mid |= shifted
            default: words.high |= shifted
            }
        }
        return words
    }

    static func unpack(_ words: KnobWords, slot: Int) -> KnobState {
        let word: UInt64 = switch slot / slotsPerWord {
        case 0: words.low
        case 1: words.mid
        default: words.high
        }
        let bits = word >> UInt64((slot % slotsPerWord) * 10)
        return KnobState(function: KnobFunction(code: bits >> 7), value: Int(bits & 0x7F))
    }
}

/// The packed knobs: lanes 1-2 in `low`, 3-4 in `mid`, 5-6 in `high`.
nonisolated struct KnobWords: Equatable, Sendable {
    var low: UInt64 = 0
    var mid: UInt64 = 0
    var high: UInt64 = 0
}

/// What one knob does and which Control Change turns it. The channel and
/// controller are nil until Learn has heard one.
nonisolated struct KnobAssignment: Codable, Equatable, Sendable {
    var function: KnobFunction
    var channel: Int?
    var controller: Int?

    var isAssigned: Bool { channel != nil && controller != nil }

    func matches(_ change: MIDIControlChange) -> Bool {
        channel == change.channel && controller == change.controller
    }

    /// "CC 21 · Ch 1", or "–" before Learn.
    var label: String {
        guard let channel, let controller else { return "–" }
        return "CC \(controller) · Ch \(channel)"
    }
}

/// The eighteen assignments, three for each of six lanes, kept per Mac: a
/// controller belongs to the desk it sits on, not to a working directory or
/// a mix.
nonisolated struct KnobSetup: Codable, Equatable, Sendable {
    /// UserDefaults key. Stored as JSON **Data** - a String written in its
    /// place reads back as nothing and the setup silently empties.
    static let storageKey = "laneKnobSetup"

    var slots: [KnobAssignment]
    /// How many knobs a lane had when this was stored: `slots` runs lane by
    /// lane, so the number says which knob is which. Nil in a setup stored
    /// before 2026-12, when a lane had two.
    var knobsPerLane: Int? = LaneKnobMath.knobsPerLane

    /// What a lane's knobs are until they are given another function.
    static let standardLane: [KnobFunction] = [.filter, .volume, .pan]

    /// The filter, the volume and the pan on every lane, nothing learned.
    /// (Until 2026-12 a lane had two knobs, a low-pass and a high-pass; a
    /// setup stored then keeps those two as they were and gets the pan.)
    static let standard = KnobSetup(slots: (0..<LaneKnobMath.slotCount).map {
        KnobAssignment(function: standardLane[$0 % LaneKnobMath.knobsPerLane])
    })

    /// Points `slot` at this Control Change, and takes it away from any
    /// other knob that had it: one CC turning two knobs would be a surprise
    /// found in the middle of a set, and learning is how one says which.
    mutating func learn(slot: Int, from change: MIDIControlChange) {
        guard slots.indices.contains(slot) else { return }
        for index in slots.indices where index != slot && slots[index].matches(change) {
            slots[index].channel = nil
            slots[index].controller = nil
        }
        slots[slot].channel = change.channel
        slots[slot].controller = change.controller
    }

    mutating func forget(slot: Int) {
        guard slots.indices.contains(slot) else { return }
        slots[slot].channel = nil
        slots[slot].controller = nil
    }

    /// The knobs this Control Change turns - one, after Learn.
    func slots(matching change: MIDIControlChange) -> [Int] {
        slots.indices.filter { slots[$0].matches(change) }
    }

    /// A setup stored for fewer knobs - fewer lanes, or two knobs a lane -
    /// keeps what was learned, knob for knob on its own lane, and gets the
    /// standard knobs for what it did not have; one stored for more is cut
    /// back.
    static func load(_ defaults: UserDefaults = .standard) -> KnobSetup {
        guard let data = defaults.data(forKey: storageKey),
              let stored = try? JSONDecoder().decode(KnobSetup.self, from: data),
              !stored.slots.isEmpty else { return .standard }
        let was = max(1, stored.knobsPerLane ?? 2)
        var setup = standard
        for (index, assignment) in stored.slots.enumerated() {
            let lane = index / was, knob = index % was
            guard lane < Clip.maxLanes, knob < LaneKnobMath.knobsPerLane else { continue }
            setup.slots[LaneKnobMath.slot(lane: lane, knob: knob)] = assignment
        }
        return setup
    }

    func save(_ defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}
