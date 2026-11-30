//
//  Tips.swift
//  Ultramix
//
//  The tips along the bottom of the window: what the thing under the pointer
//  is and what can be done with it, as Ableton's Info View does. On until it
//  is switched off in Settings › Help.
//

import Foundation

nonisolated enum Tips {
    static let storageKey = "showTips"

    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: storageKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: storageKey) }
    }
}
