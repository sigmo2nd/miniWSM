//
//  UADInsertsWindowController.swift
//  miniWSM
//
//  UAD 인서트 8칸 윈도우 (싱글턴)
//

import Cocoa
import SwiftUI

class UADInsertsWindowController: NSWindowController, NSWindowDelegate {
    static private var sharedInstance: UADInsertsWindowController?

    static func shared() -> UADInsertsWindowController {
        if sharedInstance == nil {
            sharedInstance = UADInsertsWindowController()
        }
        return sharedInstance!
    }

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "UAD 인서트 (8칸)"
        window.center()
        window.minSize = NSSize(width: 560, height: 520)
        window.setFrameAutosaveName("UADInsertsWindow")

        self.init(window: window)
        window.contentViewController = NSHostingController(rootView: UADInsertsView())
        window.delegate = self
    }

    func windowWillClose(_ notification: Notification) {
        Self.sharedInstance = nil
    }
}
