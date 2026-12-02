//
//  AppTheme.swift
//  Legacy Mix
//
//  The grounds the app is drawn on. In the dark they are darker than the
//  system's own - near black with a little blue in it - so the lanes'
//  colours, the waveforms and the accent stand out the way they do in an
//  editor meant to be looked at for hours in a dim room. In the light they
//  are the system's, untouched.
//
//  Three levels, each a little lighter than the one under it: the ground
//  the timeline lies on, the panels beside it (lane headers, the beatgrid
//  editor), and what is raised from those.
//

import SwiftUI
import AppKit

enum AppTheme {
    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    private static func grey(_ red: Int, _ green: Int, _ blue: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }

    /// What the timeline lies on, and the window behind everything.
    static let groundColor = dynamic(light: .windowBackgroundColor, dark: grey(0x0C, 0x0D, 0x10))
    /// The panels beside it.
    static let panelColor = dynamic(light: .controlBackgroundColor, dark: grey(0x13, 0x15, 0x19))
    /// What is raised from a panel: a field, a chip, a bar.
    static let raisedColor = dynamic(light: .controlBackgroundColor, dark: grey(0x1B, 0x1E, 0x24))

    static var ground: Color { Color(nsColor: groundColor) }
    static var panel: Color { Color(nsColor: panelColor) }
    static var raised: Color { Color(nsColor: raisedColor) }

    /// How much of the ground is laid over the window's glass while
    /// transparency is on: dark enough to read as the same app, thin enough
    /// that the glass still shows.
    static let glassTint = 0.62
}
