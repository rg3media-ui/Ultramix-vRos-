//
//  TipModifier.swift
//  Ultramix
//
//  `.tip(text, session)`: the tooltip a control always had, and the same
//  words in the tip line at the bottom of the window as soon as the pointer
//  is over it - no waiting for the tooltip to come up.
//

import SwiftUI

extension View {
    func tip(_ text: String, _ session: MixSession) -> some View {
        help(text).onHover { inside in
            if inside {
                session.hint = text
            } else if session.hint == text {
                session.hint = nil
            }
        }
    }
}
