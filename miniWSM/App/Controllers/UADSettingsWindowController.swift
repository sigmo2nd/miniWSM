//
//  UADSettingsWindowController.swift
//  miniWSM
//
//  UAD 채널 설정 윈도우 (싱글턴)
//

import Cocoa
import SwiftUI

class UADSettingsWindowController: NSWindowController, NSWindowDelegate {
    static private var sharedInstance: UADSettingsWindowController?

    static func shared() -> UADSettingsWindowController {
        if sharedInstance == nil {
            sharedInstance = UADSettingsWindowController()
        }
        return sharedInstance!
    }

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 540),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "UAD 채널 설정"
        window.center()
        window.minSize = NSSize(width: 540, height: 460)
        window.setFrameAutosaveName("UADSettingsWindow")

        self.init(window: window)
        window.contentViewController = NSHostingController(rootView: UADSettingsView())
        window.delegate = self
    }

    func windowWillClose(_ notification: Notification) {
        Self.sharedInstance = nil
    }
}
