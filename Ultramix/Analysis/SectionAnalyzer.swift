//
//  SectionAnalyzer.swift
//  Ultramix
//
//  A song's sections read from its sound: where the arrangement changes,
//  and what each stretch between two changes is for.
//
//  What is listened to is small: every 100 ms of the song as the power in
//  nine bands and twelve pitch classes (`SectionFeatures`). A bar is the
//  mean of its hops, laid out by the track's grid, so a line can only fall
//  where a bar begins.
//
//  Where the lines go. At every bar line the four bars before are compared
//  with the four after - how far each band moved, and how far the harmony
//  turned. That is the line's strength. The lines are then chosen together,
//  not one by one: every way of cutting the song scores the strength of its
//  lines, a bonus for sections of 8 and 4 bars (the lengths music is written
//  in) and a price for each section, and the best cut wins. A fill before a
//  chorus is a strong change one bar early; the cut that keeps the phrases
//  whole beats it.
//
//  What they are called. Each section is weighed against the song's own
//  loud level: full, thin, or in between; rising or not. With the song's
//  stems (`StemLevels`) it is also known where somebody sings and where the
//  drums play, and the names are the song form's - verse, chorus, bridge.
//  Without them nothing here can tell a voice from a synth, and the names
//  are the energy's alone: intro, groove, buildup, drop, breakdown, outro.
//
//  It is a reading by rule, not a trained ear. The lines are dependable;
//  the names are a first guess, and SongSections.swift is where the user
//  puts them right.
//

import Foundation
import Accelerate

/// A song in 100 ms steps: band powers and pitch classes.
nonisolated struct SectionFeatures: Sendable, Equatable {
    static let hopFrames = 4410
    static let hopSeconds = 0.1
    static let frameSize = 8192
    /// The edges between the nine bands, in Hz. The first two bands are the
    /// kick and the bass; the last two the hats and the air.
    static let bandEdges: [Double] = [60, 150, 300, 600, 1200, 2400, 4800, 9600]
    static let bandCount = bandEdges.count + 1
    static let lowBands = 0..<2
    static let highBands = 7..<9

    let count: Int
    /// `count` × `bandCount`: mean power of each band in each hop.
    let bands: [Float]
    /// `count` × 12: how strongly each pitch class sounds, C first.
    let chroma: [Float]

    init(count: Int, bands: [Float], chroma: [Float]) {
        precondition(bands.count == count * Self.bandCount && chroma.count == count * 12)
        self.count = count
        self.bands = bands
        self.chroma = chroma
    }

    init(audio: AudioFrames) {
        let mono = audio.monoMix()
        let size = Self.frameSize
        let count = mono.count / Self.hopFrames
        let fft = RealFFT(size: size)
        let binHz = AudioFrames.sampleRate / Double(size)
        // Each bin's band, and its pitch class where it is a note worth
        // counting: 65 Hz, under which a bin is wider than a semitone, to
        // 2 kHz, over which it is overtones and cymbals.
        var bandOf = [Int](repeating: 0, count: fft.binCount)
        var classOf = [Int](repeating: -1, count: fft.binCount)
        for bin in 1..<fft.binCount {
            let hz = Double(bin) * binHz
            bandOf[bin] = Self.bandEdges.firstIndex { hz < $0 } ?? Self.bandEdges.count
            if hz >= 65, hz <= 2000 {
                classOf[bin] = (Int((69 + 12 * log2(hz / 440)).rounded()) % 12 + 12) % 12
            }
        }
        var bands = [Float](repeating: 0, count: count * Self.bandCount)
        var chroma = [Float](repeating: 0, count: count * 12)
        var frame = [Float](repeating: 0, count: size)
        var magnitude = [Float](repeating: 0, count: fft.binCount)
        mono.withUnsafeBufferPointer { input in
            for hop in 0..<count {
                // The frame centred on the hop; past either end, silence.
                let first = hop * Self.hopFrames + Self.hopFrames / 2 - size / 2
                let from = max(first, 0), to = min(first + size, input.count)
                frame.withUnsafeMutableBufferPointer { buffer in
                    buffer.update(repeating: 0)
                    if to > from {
                        (buffer.baseAddress! + (from - first)).update(from: input.baseAddress! + from, count: to - from)
                    }
                    magnitude.withUnsafeMutableBufferPointer { fft.magnitudes(of: buffer.baseAddress!, into: $0.baseAddress!) }
                }
                for bin in 1..<fft.binCount {
                    let m = magnitude[bin]
                    bands[hop * Self.bandCount + bandOf[bin]] += m * m
                    if classOf[bin] >= 0 { chroma[hop * 12 + classOf[bin]] += m }
                }
            }
        }
        self.init(count: count, bands: bands, chroma: chroma)
    }
}

/// How loud a song's vocals and drums are along it, from its stems'
/// waveforms: the two the names of the sections turn on.
nonisolated struct StemLevels: Sendable, Equatable {
    var secondsPerBucket: Double
    /// RMS of each bucket, on the scale the waveforms share.
    var vocals: [Float]
    var drums: [Float]

    init(secondsPerBucket: Double, vocals: [Float], drums: [Float]) {
        self.secondsPerBucket = secondsPerBucket
        self.vocals = vocals
        self.drums = drums
    }

    /// From the stems' waveforms in the order of `Stem.allCases`
    /// (`Waveform.stems`); nil when they are not all there.
    init?(waveforms: [Waveform]) {
        guard waveforms.count == Stem.allCases.count else { return nil }
        func rms(_ stem: Stem) -> [Float] {
            let level = waveforms[stem.rawValue].levels[0]
            return zip(level.rmsL, level.rmsR).map { max($0, $1) }
        }
        self.init(secondsPerBucket: Double(waveforms[0].framesPerBucket) / AudioFrames.sampleRate,
                  vocals: rms(.vocals), drums: rms(.drums))
    }
}

nonisolated extension StemLevels {
    static let formatVersion: Int32 = 1

    // Raw little-endian: two Int32s (format version, bucket count), the
    // bucket length as a Float64, then the vocals and the drums as Float32.
    // A file cut short fails the size check and the song is listened to
    // again.
    func data() -> Data {
        let count = min(vocals.count, drums.count)
        var data = Data()
        [Self.formatVersion, Int32(count)].withUnsafeBytes { data.append(contentsOf: $0) }
        [secondsPerBucket].withUnsafeBytes { data.append(contentsOf: $0) }
        Array(vocals.prefix(count)).withUnsafeBytes { data.append(contentsOf: $0) }
        Array(drums.prefix(count)).withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    init?(data: Data) {
        guard data.count >= 16 else { return nil }
        let header = data.prefix(8).withUnsafeBytes { Array($0.bindMemory(to: Int32.self)) }
        let count = Int(header[1])
        guard header[0] == Self.formatVersion, count >= 0, data.count == 16 + count * 8 else { return nil }
        let seconds = Data(data.dropFirst(8).prefix(8)).withUnsafeBytes { $0.loadUnaligned(as: Double.self) }
        let floats = Data(data.dropFirst(16)).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard seconds.isFinite, seconds > 0 else { return nil }
        self.init(secondsPerBucket: seconds, vocals: Array(floats[..<count]), drums: Array(floats[count...]))
    }
}

/// Listens to a separation as it runs and keeps only how loud the vocals
/// and the drums are, every 100 ms: what the sections' names need of a
/// song's stems, at a few kilobytes instead of forty megabytes. Fed with
/// the separator's blocks (`StemSeparator.separate`), each stem's in order.
nonisolated struct StemListener {
    private let hop = SectionFeatures.hopFrames
    private var sums: [[Double]]
    private var position: [Int]

    init(frames: Int) {
        let count = max(1, (frames + SectionFeatures.hopFrames - 1) / SectionFeatures.hopFrames)
        sums = Array(repeating: [Double](repeating: 0, count: count), count: Stem.stored.count)
        position = Array(repeating: 0, count: Stem.stored.count)
    }

    mutating func add(stem: Int, left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) {
        guard sums.indices.contains(stem) else { return }
        var done = 0
        while done < count {
            let bucket = position[stem] / hop
            guard bucket < sums[stem].count else { break }
            let n = min(count - done, (bucket + 1) * hop - position[stem])
            var l: Float = 0, r: Float = 0
            vDSP_svesq(left + done, 1, &l, vDSP_Length(n))
            vDSP_svesq(right + done, 1, &r, vDSP_Length(n))
            sums[stem][bucket] += Double(l) + Double(r)
            position[stem] += n
            done += n
        }
    }

    /// What was heard, as RMS a bucket.
    var levels: StemLevels {
        func rms(_ stem: Stem) -> [Float] {
            guard let i = Stem.stored.firstIndex(of: stem) else { return [] }
            return sums[i].map { Float(($0 / Double(2 * hop)).squareRoot()) }
        }
        return StemLevels(secondsPerBucket: SectionFeatures.hopSeconds, vocals: rms(.vocals), drums: rms(.drums))
    }
}

nonisolated enum SectionAnalyzer {
    /// One bar of the song as the analyser hears it.
    struct Bar: Sendable {
        /// dB of each band.
        var bands: [Double]
        var chroma: [Double]
        /// The whole bar's level, its kick and bass, and its top, in dB.
        var level: Double
        var low: Double
        var high: Double
        /// Whether somebody sings and the drums play; nil without stems.
        var vocals: Bool?
        var drums: Bool?
        /// How loud the singing is against the song's own loud singing, dB;
        /// nil without stems.
        var vocalLevel: Double?
    }

    /// Bars compared on either side of a line.
    static let window = 4
    /// dB a band moves, averaged over the bands, to count as much as the
    /// harmony turning all the way round.
    static let bandScale = 6.0
    /// What every section costs: a line weaker than this, with no phrase
    /// length to speak for it, is not drawn.
    static let sectionPrice = 0.55
    /// Shorter than this a song is not cut up at all.
    static let fewestBars = 8

    /// How far under the song's loud level a section may be and still be
    /// full, and how far under it is thin.
    static let fullDropDB = 3.0
    static let thinDropDB = 8.0

    /// The song's sections; empty when it is too short or has no grid to
    /// lay bars on.
    static func sections(features: SectionFeatures, grid: SourceGrid, stems: StemLevels? = nil) -> [SongSection] {
        guard let layout = bars(features: features, grid: grid, stems: stems) else { return [] }
        let bars = layout.bars
        // The music itself: bars of silence before it and the last of a
        // fade after it are not weighed, and belong to the first and last
        // sections.
        let body = percentile(bars.map(\.level), 0.7)
        guard let first = bars.firstIndex(where: { $0.level > body - silentDropDB }),
              let last = bars.lastIndex(where: { $0.level > body - silentDropDB }), last - first + 1 >= fewestBars
        else { return [] }
        let music = Array(bars[first...last])
        let strength = novelty(music)
        let lines = cut(scaled(strength))
        let kinds = names(music, lines: lines)
        var result: [SongSection] = []
        for (i, line) in lines.enumerated() {
            // Two of a name side by side are one section, unless both are
            // phrases long and the song really changes between them: a
            // second verse over a new backing stays a second verse.
            if i > 0, kinds[i] == kinds[i - 1] {
                let before = line - lines[i - 1], after = (i + 1 < lines.count ? lines[i + 1] : music.count) - line
                if before < 8 || after < 8 || strength[line] < keptLine { continue }
            }
            let bar = layout.firstBar + first + line
            let seconds = i == 0 ? 0 : grid.seconds(atBeat: Double(bar * Clip.beatsPerBar))
            result.append(SongSection(startSeconds: seconds, kind: kinds[i]))
        }
        return result
    }

    /// Under the song's loud level by this much, a bar at either end is
    /// silence or the tail of a fade.
    static let silentDropDB = 20.0
    /// A line between two sections of one name is kept from this strength.
    static let keptLine = 0.5
    /// The strength the strongest lines of a song are brought up to where
    /// they fall short of it, and the most they are multiplied by.
    static let usualPeak = 0.7
    static let mostScaling = 2.5

    /// A song that keeps one arrangement from start to end - the same
    /// drums and bass under every verse and chorus - changes little
    /// anywhere, and by the measure of other songs has no sections. Its
    /// lines are weighed against its own: where the strongest of them are
    /// weak, all are scaled up, never down.
    static func scaled(_ novelty: [Double]) -> [Double] {
        let inner = novelty.dropFirst(2).dropLast(2)
        guard inner.count >= fewestBars else { return novelty }
        let peak = percentile(Array(inner), 0.9)
        guard peak > 0 else { return novelty }
        let factor = min(max(usualPeak / peak, 1), mostScaling)
        return novelty.map { $0 * factor }
    }

    // MARK: - Bars

    /// The song's bars from the first whole one in the file to the end of
    /// the music. `firstBar` is the number of the first, counted from bar
    /// one - negative where the music starts bars before it.
    static func bars(features: SectionFeatures, grid: SourceGrid,
                     stems: StemLevels? = nil) -> (firstBar: Int, bars: [Bar])? {
        guard grid.bpm.isFinite, grid.bpm > 0, features.count > 0 else { return nil }
        let perBar = Double(Clip.beatsPerBar)
        let measured = Double(features.count) * SectionFeatures.hopSeconds
        let end = min(grid.soundEndSeconds ?? grid.durationSeconds, grid.durationSeconds, measured)
        let firstBar = Int((grid.beat(atSeconds: 0) / perBar - 1e-6).rounded(.up))
        let lastBar = Int((grid.beat(atSeconds: end) / perBar + 1e-6).rounded(.down))
        guard lastBar - firstBar >= fewestBars, lastBar - firstBar < 100_000 else { return nil }

        let bandCount = SectionFeatures.bandCount
        var bars: [Bar] = []
        var vocalDB: [Double] = [], drumDB: [Double] = []
        for bar in firstBar..<lastBar {
            let from = grid.seconds(atBeat: Double(bar) * perBar), to = grid.seconds(atBeat: Double(bar + 1) * perBar)
            let h0 = min(max(0, Int(from / SectionFeatures.hopSeconds)), features.count - 1)
            let h1 = min(max(h0 + 1, Int(to / SectionFeatures.hopSeconds)), features.count)
            var power = [Double](repeating: 0, count: bandCount)
            var chroma = [Double](repeating: 0, count: 12)
            for hop in h0..<h1 {
                for band in 0..<bandCount { power[band] += Double(features.bands[hop * bandCount + band]) }
                for pitch in 0..<12 { chroma[pitch] += Double(features.chroma[hop * 12 + pitch]) }
            }
            let n = Double(h1 - h0)
            power = power.map { $0 / n }
            func dB(_ p: Double) -> Double { 10 * log10(max(p, 1e-12)) }
            bars.append(Bar(bands: power.map(dB), chroma: chroma, level: dB(power.reduce(0, +)),
                            low: dB(SectionFeatures.lowBands.reduce(0) { $0 + power[$1] }),
                            high: dB(SectionFeatures.highBands.reduce(0) { $0 + power[$1] })))
            if let stems {
                func level(_ values: [Float]) -> Double {
                    let b0 = min(max(0, Int(from / stems.secondsPerBucket)), max(values.count - 1, 0))
                    let b1 = min(max(b0 + 1, Int(to / stems.secondsPerBucket)), values.count)
                    guard b1 > b0 else { return -120 }
                    var sum = 0.0
                    for i in b0..<b1 { sum += Double(values[i]) * Double(values[i]) }
                    return dB(sum / Double(b1 - b0))
                }
                vocalDB.append(level(stems.vocals))
                drumDB.append(level(stems.drums))
            }
        }
        // Nothing counts as further down than 60 dB under the loudest bar,
        // and no band as further than `bandReach` under its own loud bars:
        // dB make much of little, and a quiet passage would otherwise be
        // all change - one soft note more is ten dB.
        let floor = (bars.map(\.level).max() ?? 0) - 60
        let bandFloor = (0..<bandCount).map { band in percentile(bars.map { $0.bands[band] }, 0.7) - bandReach }
        for i in bars.indices {
            for band in 0..<bandCount { bars[i].bands[band] = max(bars[i].bands[band], bandFloor[band]) }
            bars[i].level = max(bars[i].level, floor)
            bars[i].low = max(bars[i].low, floor)
            bars[i].high = max(bars[i].high, floor)
        }
        if stems != nil {
            // A stem is there in a bar that comes within `stemReach` of its
            // own loud bars. A song whose loudest vocal is a whisper of the
            // separator's leftovers has no vocals at all.
            let vocalTop = percentile(vocalDB, 0.9), drumTop = percentile(drumDB, 0.9)
            let sung = vocalTop > stemFloorDB, drummed = drumTop > stemFloorDB
            for i in bars.indices {
                bars[i].vocals = sung && vocalDB[i] > vocalTop - stemReach
                bars[i].vocalLevel = max(vocalDB[i] - vocalTop, -stemReach)
                bars[i].drums = drummed && drumDB[i] > drumTop - stemReach
            }
        }
        return (firstBar, bars)
    }

    /// Under this, on the stems' waveform scale, a stem's loudest bars are
    /// leftovers, not an instrument.
    static let stemFloorDB = -50.0
    /// How far under its own loud bars a stem still counts as playing.
    static let stemReach = 14.0
    /// How far under its own loud bars a band is followed.
    static let bandReach = 24.0

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return -120 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
    }

    // MARK: - Lines

    /// How strongly the song changes at each bar line: `result[j]` compares
    /// the bars before bar `j` with those from it. 0 at either end.
    static func novelty(_ bars: [Bar]) -> [Double] {
        let n = bars.count
        var result = [Double](repeating: 0, count: n + 1)
        guard n >= 4 else { return result }
        for j in 2...(n - 2) {
            let before = max(0, j - window)..<j, after = j..<min(n, j + window)
            result[j] = distance(bars, before, after)
        }
        return result
    }

    /// How unlike two stretches of bars are: their bands apart, in units of
    /// `bandScale`, plus how far their harmony has turned (0 the same notes,
    /// 1 none in common).
    static func distance(_ bars: [Bar], _ a: Range<Int>, _ b: Range<Int>) -> Double {
        let bandCount = bars[0].bands.count
        var bands = 0.0
        for band in 0..<bandCount {
            let ma = a.reduce(0.0) { $0 + bars[$1].bands[band] } / Double(a.count)
            let mb = b.reduce(0.0) { $0 + bars[$1].bands[band] } / Double(b.count)
            bands += abs(ma - mb)
        }
        var ca = [Double](repeating: 0, count: 12), cb = ca
        for i in a { for p in 0..<12 { ca[p] += bars[i].chroma[p] } }
        for i in b { for p in 0..<12 { cb[p] += bars[i].chroma[p] } }
        var dot = 0.0, na = 0.0, nb = 0.0
        for p in 0..<12 {
            dot += ca[p] * cb[p]
            na += ca[p] * ca[p]
            nb += cb[p] * cb[p]
        }
        let turn = na > 0 && nb > 0 ? 1 - dot / (na * nb).squareRoot() : 0
        // With stems: a voice coming in or the drums going out is a change
        // whatever the bands say.
        func share(_ range: Range<Int>, _ part: KeyPath<Bar, Bool?>) -> Double {
            Double(range.filter { bars[$0][keyPath: part] == true }.count) / Double(range.count)
        }
        let parts = abs(share(a, \.vocals) - share(b, \.vocals)) + abs(share(a, \.drums) - share(b, \.drums))
        return bands / Double(bandCount) / bandScale + turn + stemWeight * parts
    }

    /// What a stem coming in or going out between two stretches counts.
    static let stemWeight = 0.6

    /// What a section's length adds to its score: music is written in
    /// phrases of eight and four bars, and a cut that keeps them is the
    /// likelier one.
    static func phraseBonus(_ bars: Int) -> Double {
        if bars % 8 == 0 { return 0.3 }
        if bars % 4 == 0 { return 0.15 }
        return bars % 2 == 0 ? -0.2 : -0.6
    }

    /// No section inside a song is shorter. A change is heard for bars on
    /// either side of where it happens, and without this the strongest
    /// ones would each be drawn as two or three lines.
    static let shortestBars = 4

    /// The bar lines sections start on, the first always 0: the cut of the
    /// song that scores best (see the top of this file).
    static func cut(_ novelty: [Double]) -> [Int] {
        let n = novelty.count - 1
        guard n >= 1 else { return [0] }
        var best = [Double](repeating: -.infinity, count: n + 1)
        var from = [Int](repeating: 0, count: n + 1)
        best[0] = 0
        for j in 1...n {
            for i in 0..<j where best[i] > -.infinity {
                // The song's first and last sections may be any length:
                // they start and end where the music does, not on a phrase.
                let edge = i == 0 || j == n
                guard edge || j - i >= shortestBars else { continue }
                let bonus = edge ? max(0, phraseBonus(j - i)) : phraseBonus(j - i)
                let score = best[i] + (j < n ? novelty[j] : 0) + bonus - sectionPrice
                if score > best[j] {
                    best[j] = score
                    from[j] = i
                }
            }
        }
        var lines: [Int] = []
        var j = n
        while j > 0 {
            j = from[j]
            lines.append(j)
        }
        return lines.reversed()
    }

    // MARK: - Names

    private enum Energy { case full, middle, thin }

    /// The singing in a sung section is at least this loud against the
    /// song's loud singing.
    static let sungLevelDB = -8.5
    /// How unlike every verse before it a bridge is.
    static let bridgeDistance = 0.45

    private struct Stretch {
        var range: Range<Int>
        var bars: Int { range.count }
        /// Against the song's loud level, dB.
        var level = 0.0
        var low = 0.0
        var high = 0.0
        /// How far the level and the top climb from its first bar to its
        /// last, dB.
        var rise = 0.0
        var highRise = 0.0
        /// The share of its bars somebody sings in, the drums play in.
        var vocals: Double?
        var drums: Double?
        /// How loud the singing is in it, against the song's loud singing.
        var vocalLevel = 0.0
        var energy = Energy.middle
        var kind: SectionKind?
    }

    /// A name for each section the lines make.
    static func names(_ bars: [Bar], lines: [Int]) -> [SectionKind] {
        let body = percentile(bars.map(\.level), 0.7)
        let lowBody = percentile(bars.map(\.low), 0.7)
        let highBody = percentile(bars.map(\.high), 0.7)
        let stems = bars.first?.vocals != nil

        func slope(_ values: [Double]) -> Double {
            let n = Double(values.count)
            guard values.count >= 3 else { return 0 }
            let mx = (n - 1) / 2, my = values.reduce(0, +) / n
            var num = 0.0, den = 0.0
            for (i, v) in values.enumerated() {
                num += (Double(i) - mx) * (v - my)
                den += (Double(i) - mx) * (Double(i) - mx)
            }
            return num / den * (n - 1)
        }

        var stretches: [Stretch] = []
        for (i, line) in lines.enumerated() {
            let range = line..<(i + 1 < lines.count ? lines[i + 1] : bars.count)
            let own = bars[range]
            let n = Double(range.count)
            var s = Stretch(range: range)
            s.level = own.reduce(0) { $0 + $1.level } / n - body
            s.low = own.reduce(0) { $0 + $1.low } / n - lowBody
            s.high = own.reduce(0) { $0 + $1.high } / n - highBody
            s.rise = slope(own.map(\.level))
            s.highRise = slope(own.map(\.high))
            if stems {
                s.vocals = Double(own.filter { $0.vocals == true }.count) / n
                s.drums = Double(own.filter { $0.drums == true }.count) / n
                s.vocalLevel = own.reduce(0) { $0 + ($1.vocalLevel ?? 0) } / n
            }
            if let drums = s.drums {
                s.energy = drums < 0.25 || s.level <= -thinDropDB ? .thin
                    : (s.level >= -fullDropDB && drums >= 0.6 ? .full : .middle)
            } else {
                s.energy = s.level <= -thinDropDB || s.low <= -12 ? .thin
                    : (s.level >= -fullDropDB && s.low >= -6 ? .full : .middle)
            }
            stretches.append(s)
        }
        let count = stretches.count
        guard count > 1 else { return stretches.map { _ in .groove } }

        // A song with singing in a fifth of its bars is a song; less is a
        // track with a voice in it.
        let sungBars = bars.filter { $0.vocals == true }.count
        let song = stems && Double(sungBars) >= 0.2 * Double(bars.count)
        // Sung: a voice in half its bars, and not just the odd shout - a
        // hook with a word thrown in is an instrumental.
        func sung(_ s: Stretch) -> Bool { (s.vocals ?? 0) >= 0.5 && s.vocalLevel >= sungLevelDB }

        // Intro and outro. In a song: what comes before the first singing
        // and after the last. Otherwise: the first and last sections, and
        // what lies between them and the first and last full ones.
        let quarter = bars.count / 4
        if song {
            var i = 0
            while i < count - 1, !sung(stretches[i]), stretches[i].range.upperBound <= max(quarter, 16) {
                stretches[i].kind = .intro
                i += 1
            }
            var j = count - 1
            // After the last singing - or a last few thin bars, sung or not.
            while j > i, !sung(stretches[j]) || (stretches[j].energy == .thin && stretches[j].bars < 8),
                  bars.count - stretches[j].range.lowerBound <= max(quarter, 16) {
                stretches[j].kind = .outro
                j -= 1
            }
        } else {
            var i = 0
            while i < count - 1, stretches[i].range.upperBound <= max(quarter, 16),
                  i == 0 ? stretches[i].bars <= 32 : stretches[i].energy != .full && stretches[i - 1].energy != .full {
                stretches[i].kind = .intro
                i += 1
            }
            var j = count - 1
            while j > i, bars.count - stretches[j].range.lowerBound <= max(quarter, 16),
                  j == count - 1 ? stretches[j].bars <= 32 : stretches[j].energy != .full && stretches[j + 1].energy != .full {
                stretches[j].kind = .outro
                j -= 1
            }
        }

        // The choruses of a song: its sung sections that are not thin and
        // stand out above the others - louder, brighter, and above all
        // sung louder, with the doubled and backing voices a chorus has.
        // How far out is measured by the song's own spread.
        var chorus = Set<Int>()
        if song {
            func weight(_ s: Stretch) -> Double { s.level + 0.3 * s.high + 0.6 * s.vocalLevel }
            let sungOnes = stretches.indices.filter { stretches[$0].kind == nil && sung(stretches[$0]) && stretches[$0].energy != .thin }
            if sungOnes.count >= 2 {
                let weights = sungOnes.map { weight(stretches[$0]) }
                let top = weights.max()!
                let spread = top - percentile(weights, 0.25)
                if spread >= 1.0 {
                    let reach = min(max(0.32 * spread, 1.0), 2.0)
                    for (k, i) in sungOnes.enumerated() where weights[k] >= top - reach { chorus.insert(i) }
                    // Every one of them a chorus is no reading at all.
                    if chorus.count == sungOnes.count { chorus = [] }
                }
            }
        }

        var heardFull = false
        for i in stretches.indices {
            defer { if stretches[i].energy == .full { heardFull = true } }
            guard stretches[i].kind == nil else { continue }
            let s = stretches[i]
            let before = i > 0 ? stretches[i - 1].kind : nil
            let next = i + 1 < count ? stretches[i + 1] : nil
            let climbing = (s.rise >= 2.5 || s.highRise >= 4) && s.bars <= 16
                && next.map { $0.energy == .full && $0.level - s.level >= 2 } == true
            let afterTension = before == .buildup || before == .breakdown || before == .breakFill
            // Coming in well over what was there is a drop as much as
            // coming out of a buildup is.
            let jump = i > 0 && s.level - stretches[i - 1].level >= 3
            if chorus.contains(i) {
                stretches[i].kind = .chorus
            } else if song && sung(s) {
                // Sung with the drums out: a breakdown once the song has
                // been in full swing, a verse before it has.
                if s.drums.map({ $0 < 0.25 }) == true && heardFull {
                    stretches[i].kind = .breakdown
                } else if climbing && chorus.contains(i + 1) && s.bars <= 8 {
                    stretches[i].kind = .preChorus
                } else {
                    stretches[i].kind = .verse
                }
            } else if s.energy == .thin {
                stretches[i].kind = climbing ? .buildup : (s.bars >= 8 ? .breakdown : .breakFill)
            } else if climbing && s.energy != .full {
                stretches[i].kind = .buildup
            } else if s.energy == .full && (afterTension || (song && jump)) {
                stretches[i].kind = .drop
            } else if song {
                stretches[i].kind = before == .chorus && s.bars <= 8 ? .postChorus : .instrumental
            } else {
                stretches[i].kind = .groove
            }
        }

        // The bridge: what is sung between the last chorus and the one
        // before it, where the song has had two by then and no verse before
        // sounds like it. One a song.
        if song, let lastChorus = stretches.lastIndex(where: { $0.kind == .chorus }) {
            var start = lastChorus
            while start > 0, stretches[start - 1].kind == .chorus { start -= 1 }
            var i = start - 1
            if i >= 0, stretches[i].kind == .preChorus || stretches[i].kind == .buildup { i -= 1 }
            var runs = 0
            for k in 0..<max(i, 0) where stretches[k].kind == .chorus && (k == 0 || stretches[k - 1].kind != .chorus) {
                runs += 1
            }
            if i > 0, runs >= 2, stretches[i].kind == .verse || stretches[i].kind == .breakdown {
                let verses = stretches[..<i].filter { $0.kind == .verse }
                if verses.allSatisfy({ distance(bars, $0.range, stretches[i].range) > bridgeDistance }) {
                    stretches[i].kind = .bridge
                }
            }
        }
        return stretches.map { $0.kind ?? .groove }
    }
}
