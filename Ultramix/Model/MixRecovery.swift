//
//  MixRecovery.swift
//  Ultramix
//
//  The autosave: a copy of the open mix's unsaved changes, kept beside the
//  library so that a crash or a power cut costs half a minute and not an
//  evening.
//
//  It is not the mix's file. Saving writes the mix where the user put it and
//  takes the autosave away; so do New, Open and a quit that was answered.
//  The autosave is only ever there while changes are unsaved, and so its
//  being there at launch means the last session ended without an answer -
//  which is when it is offered back.
//
//  One file per working directory, since one mix is open in it.
//

import Foundation

nonisolated struct MixRecovery: Codable, Sendable, Equatable {
    static let fileName = "Ultramix Autosave.json"
    /// How often the open mix is looked at; it is written only when it has
    /// changed since the last time.
    static let interval: TimeInterval = 30
    static let format = "ultramix-autosave"

    /// The mix file the changes belong to, as its name in the Mixes folder
    /// or its full path elsewhere; nil for a mix never saved.
    var original: String?
    /// When it was written, in seconds since 1970 - a number, so that no
    /// date format has to agree between the writer and the reader.
    var savedAt: Double
    var mix: MixDocument

    init(original: String?, savedAt: Double, mix: MixDocument) {
        self.original = original
        self.savedAt = savedAt
        self.mix = mix
    }

    enum CodingKeys: String, CodingKey { case format, original, savedAt, mix }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.format, forKey: .format)
        try c.encodeIfPresent(original, forKey: .original)
        try c.encode(savedAt, forKey: .savedAt)
        try c.encode(mix, forKey: .mix)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(String.self, forKey: .format) == Self.format else {
            throw EditError("This is not a Legacy Mix autosave.")
        }
        original = try c.decodeIfPresent(String.self, forKey: .original)
        savedAt = try c.decodeIfPresent(Double.self, forKey: .savedAt) ?? 0
        mix = try c.decode(MixDocument.self, forKey: .mix)
    }

    func fileData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func load(from data: Data) throws -> MixRecovery {
        try JSONDecoder().decode(MixRecovery.self, from: data)
    }

    /// Where a working directory keeps its autosave.
    static func url(in root: URL) -> URL { root.appendingPathComponent(fileName) }

    /// How a mix file is named in the autosave: by its name alone inside
    /// the Mixes folder, so the working directory can move; by its whole
    /// path anywhere else.
    static func name(for file: URL?, mixes: URL) -> String? {
        guard let file else { return nil }
        let folder = file.deletingLastPathComponent().standardizedFileURL.path
        return folder == mixes.standardizedFileURL.path ? file.lastPathComponent : file.standardizedFileURL.path
    }

    /// The file a stored name means.
    static func file(named name: String?, mixes: URL) -> URL? {
        guard let name, !name.isEmpty else { return nil }
        return name.hasPrefix("/") ? URL(fileURLWithPath: name) : mixes.appendingPathComponent(name)
    }
}
