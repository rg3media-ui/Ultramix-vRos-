//
//  SongSections.swift
//  Ultramix
//
//  How a song is built: its intro, verses, choruses, buildups, drops and
//  outro, each a stretch of the file with a name.
//
//  A section is a spot in the *song*, like a cue point, so it is kept in
//  seconds of the file: correcting a tempo moves the grid over the music,
//  not the music, and a chorus stays where the chorus is. A section runs
//  from its start to the next one's, the last to the end of the music.
//
//  There are two lists and they are never merged, the way a grid and its
//  correction are not. The analyser's reading (SectionAnalyzer.swift) is
//  worked out when a song is in the mix and kept nowhere. The moment the
//  user renames a section, splits one or moves a line, the whole list as it
//  then stands becomes the track's own (`Track.sections`) and the analyser
//  has nowhere to write: a later, different reading cannot undo a label
//  somebody set by ear. Reset gives the list back to the analyser.
//

import Foundation

/// What a section of a song is for. The names a DJ calls them by.
nonisolated enum SectionKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case intro, verse, preChorus, chorus, postChorus, bridge, instrumental
    case buildup, drop, breakdown, breakFill = "break", groove, outro

    var id: String { rawValue }

    var title: String {
        switch self {
        case .intro: "Intro"
        case .verse: "Verse"
        case .preChorus: "Pre-Chorus"
        case .chorus: "Chorus"
        case .postChorus: "Post-Chorus"
        case .bridge: "Bridge"
        case .instrumental: "Instrumental"
        case .buildup: "Buildup"
        case .drop: "Drop"
        case .breakdown: "Breakdown"
        case .breakFill: "Break"
        case .groove: "Groove"
        case .outro: "Outro"
        }
    }

    /// The colour it is drawn in, the same on every lane: a chorus is told
    /// by its colour before its name is read. Vivid, for a dark ground -
    /// the waveform of the section is drawn in it. Intro and outro share
    /// one, as the two ends of a song; what sings is warm or green, what
    /// only plays is blue-green, tension is orange and its release violet.
    var hex: String {
        switch self {
        case .intro, .outro: "2E86FF"
        case .verse: "12B886"
        case .preChorus: "F2A20C"
        case .chorus: "F2466F"
        case .postChorus: "D453E0"
        case .bridge: "A47CF3"
        case .instrumental: "24B4DC"
        case .buildup: "FA7B1F"
        case .drop: "7559FF"
        case .breakdown: "B3A57A"
        case .breakFill: "8496AB"
        case .groove: "12C4B5"
        }
    }
}

nonisolated struct SongSection: Codable, Sendable, Equatable {
    /// Where it starts in the song's file, in seconds.
    var startSeconds: Double
    var kind: SectionKind

    init(startSeconds: Double, kind: SectionKind) {
        self.startSeconds = max(0, startSeconds)
        self.kind = kind
    }
}

/// How the model reaches a track's sections without depending on the
/// library, as `CueLookup` reaches its cues.
typealias SectionLookup = (UUID) -> [SongSection]

/// A section of a clip's song where it lies on the timeline.
nonisolated struct PlacedSection: Sendable, Equatable {
    /// Its place in the track's list.
    var index: Int
    var kind: SectionKind
    /// Timeline beats.
    var start: Double
    var end: Double
}

nonisolated enum SectionRules {
    /// Two lines nearer than this are one: nothing shorter is a section.
    static let shortestSeconds = 0.5

    /// In time order, nothing outside the song, no two starts on one spot;
    /// the first reaches back to the start of the file, so every moment of
    /// the song is in a section.
    static func valid(_ sections: [SongSection], duration: Double) -> [SongSection] {
        var result: [SongSection] = []
        for section in sections.sorted(by: { $0.startSeconds < $1.startSeconds })
        where section.startSeconds.isFinite && section.startSeconds < duration - shortestSeconds {
            if let last = result.last, section.startSeconds - last.startSeconds < shortestSeconds { continue }
            result.append(section)
        }
        if !result.isEmpty { result[0].startSeconds = 0 }
        return result
    }

    /// The section a moment of the song lies in.
    static func index(_ sections: [SongSection], atSeconds seconds: Double) -> Int? {
        sections.lastIndex { $0.startSeconds <= seconds } ?? (sections.isEmpty ? nil : 0)
    }

    /// Where a section starts and ends, in seconds of the file.
    static func span(_ sections: [SongSection], _ index: Int, duration: Double) -> (start: Double, end: Double)? {
        guard sections.indices.contains(index) else { return nil }
        let end = index + 1 < sections.count ? sections[index + 1].startSeconds : duration
        return (sections[index].startSeconds, max(end, sections[index].startSeconds))
    }

    /// Another name for the section at `seconds`.
    static func relabelling(_ sections: [SongSection], atSeconds seconds: Double, as kind: SectionKind) -> [SongSection] {
        guard let i = index(sections, atSeconds: seconds) else { return sections }
        var result = sections
        result[i].kind = kind
        return result
    }

    /// A new line at `seconds`: the section there becomes two of its kind.
    /// Nothing happens within `shortestSeconds` of a line that is there.
    static func splitting(_ sections: [SongSection], atSeconds seconds: Double, duration: Double) -> [SongSection] {
        guard let i = index(sections, atSeconds: seconds), seconds < duration - shortestSeconds,
              !sections.contains(where: { abs($0.startSeconds - seconds) < shortestSeconds }) else { return sections }
        var result = sections
        result.insert(SongSection(startSeconds: seconds, kind: sections[i].kind), at: i + 1)
        return result
    }

    /// The line the section at `seconds` starts on taken away: it becomes
    /// part of the one before. The first section has no line to take.
    static func joiningWithPrevious(_ sections: [SongSection], atSeconds seconds: Double) -> [SongSection] {
        guard let i = index(sections, atSeconds: seconds), i > 0 else { return sections }
        var result = sections
        result.remove(at: i)
        return result
    }

    /// The line nearest `seconds` moved there - the start of the song's
    /// first section is not a line and stays. Refused where it would cross
    /// a neighbour or leave a section shorter than `shortestSeconds`.
    static func movingNearestLine(_ sections: [SongSection], toSeconds seconds: Double, duration: Double) -> [SongSection] {
        guard sections.count > 1 else { return sections }
        let i = (1..<sections.count).min { abs(sections[$0].startSeconds - seconds) < abs(sections[$1].startSeconds - seconds) }!
        let low = sections[i - 1].startSeconds + shortestSeconds
        let high = (i + 1 < sections.count ? sections[i + 1].startSeconds : duration) - shortestSeconds
        guard seconds >= low, seconds <= high else { return sections }
        var result = sections
        result[i].startSeconds = seconds
        return result
    }

    /// The sections of a clip's song where they lie on the timeline, given
    /// the pieces the clip plays (`SourceGrid.pieces(of:)`, every segment's).
    /// A looping clip shows a section once in every copy; a section a
    /// warped track cuts into several pieces is one stretch again.
    static func placed(_ sections: [SongSection], duration: Double, pieces: [SourcePiece]) -> [PlacedSection] {
        var result: [PlacedSection] = []
        for piece in pieces where piece.end > piece.start {
            for i in sections.indices {
                guard let span = span(sections, i, duration: duration) else { continue }
                let start = max(piece.start, piece.fileStart + span.start * piece.bpm / 60)
                let end = min(piece.end, piece.fileStart + span.end * piece.bpm / 60)
                guard end - start > 1e-6 else { continue }
                if let last = result.last, last.index == i, abs(last.end - start) < 1e-6 {
                    result[result.count - 1].end = end
                } else {
                    result.append(PlacedSection(index: i, kind: sections[i].kind, start: start, end: end))
                }
            }
        }
        return result
    }

    /// The moment of the song that plays at a timeline beat inside one of
    /// the clip's pieces; nil outside all of them.
    static func seconds(atBeat beat: Double, pieces: [SourcePiece]) -> Double? {
        guard let piece = pieces.first(where: { beat >= $0.start - 1e-9 && beat <= $0.end + 1e-9 }) else { return nil }
        return max(0, (beat - piece.fileStart) * 60 / piece.bpm)
    }
}

nonisolated extension SourceGrid {
    /// The bar line of the song nearest a moment of it, in seconds: where a
    /// section line set by hand lands. Bar one counts; nothing before the
    /// start of the file does.
    func nearestBarSeconds(_ seconds: Double) -> Double {
        let perBar = Double(Clip.beatsPerBar)
        let bar = (beat(atSeconds: seconds) / perBar).rounded()
        let snapped = self.seconds(atBeat: bar * perBar)
        return snapped >= 0 ? snapped : self.seconds(atBeat: (bar + 1) * perBar)
    }
}
