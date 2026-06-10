//
//  CubaseHelpWindowController.swift
//  miniWSM
//
//  Cubase 디스플레이 절전 안내 창 (싱글턴)
//

import Cocoa
import SwiftUI

class CubaseHelpWindowController: NSWindowController, NSWindowDelegate {
    static private var sharedInstance: CubaseHelpWindowController?

    static func shared() -> CubaseHelpWindowController {
        if sharedInstance == nil {
            sharedInstance = CubaseHelpWindowController()
        }
        return sharedInstance!
    }

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 720),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Cubase 연동 안내"
        window.center()
        window.minSize = NSSize(width: 520, height: 480)
        window.setFrameAutosaveName("CubaseHelpWindow")

        self.init(window: window)

        window.contentViewController = NSHostingController(rootView: CubaseHelpView())
        window.delegate = self
    }

    func windowWillClose(_ notification: Notification) {
        Self.sharedInstance = nil
    }
}
