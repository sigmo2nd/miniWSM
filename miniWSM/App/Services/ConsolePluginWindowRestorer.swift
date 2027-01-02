//
//  ConsolePluginWindowRestorer.swift
//  miniWSM
//
//  디스플레이 절전 복귀 후 UAD Console 플러그인 창이 메인 화면(DQHD) 위쪽 끝(y=30, x는 유지)으로
//  밀려나고, 4K로 되돌리면 GUI가 깨지는 문제를 자동 복구한다.
//
//  원인 (2026-12-22~24 winlog 실측): wake 후 DQHD가 ~5초간 REMOVE되는 동안 창 재배치가 일어나고
//  플러그인 창은 원위치로 돌아오지 않는다. Console 본창은 macOS가 복원한다.
//  사용자 확인: View/Window → "Show/Hide Floating Windows"(Shift+W) 두 번이면 깨진 GUI가
//  복구된다 (위치는 안 돌아옴).
//
//  동작:
//  - screensDidSleep: Console의 플러그인 창(제목 "채널, 슬롯" 형식, 본창 제외) 위치를 저장.
//  - displaysSettledAfterWake: 위치가 달라진 창만 저장 위치로 옮기고(AXPosition),
//    하나라도 옮겼으면 "Show/Hide Floating Windows" 메뉴를 두 번 눌러 다시 그리게 한다.
//    옮길 창이 없으면(짧은 절전 등) 아무것도 하지 않는다.
//  - 손쉬운 사용 권한 필요. 없으면 시작 시 한 번 요청하고, 그 뒤로는 조용히 건너뛴다.
//  - Console의 세션·인서트·오디오 설정은 건드리지 않는다 (창 위치와 메뉴 표시 토글만).
//

import Cocoa
import ApplicationServices

final class ConsolePluginWindowRestorer {
    static let shared = ConsolePluginWindowRestorer()

    private static let consoleBundleID = "com.uaudio.console3"
    private static let mainWindowPrefix = "UAD Console"
    private static let floatingMenuTitle = "Show/Hide Floating Windows"
    private static let moveTolerance: CGFloat = 2
    private static let toggleGap: TimeInterval = 0.6

    private var saved: [String: CGPoint] = [:]
    private var observers: [NSObjectProtocol] = []

    func start() {
        guard observers.isEmpty else { return }
        if !AXIsProcessTrusted() {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            SSCLogger.log("Console 창 복원: 손쉬운 사용 권한 없음 — 권한 요청", category: .warning, level: .info)
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.snapshot() })
        observers.append(NotificationCenter.default.addObserver(
            forName: .displaysSettledAfterWake, object: nil, queue: .main
        ) { [weak self] _ in self?.restore() })
    }

    func stop() {
        for o in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
            NotificationCenter.default.removeObserver(o)
        }
        observers.removeAll()
    }

    // MARK: - 저장 / 복원

    private func snapshot() {
        // 진단용 로그는 level .warning (디스크에 남음). info/debug는 메모리에만 있어 금방 사라진다.
        guard AXIsProcessTrusted() else {
            SSCLogger.log("Console 창 위치 저장 건너뜀: 손쉬운 사용 권한 없음", category: .warning, level: .warning)
            return
        }
        guard let app = Self.consoleApp() else { saved = [:]; return }
        var s: [String: CGPoint] = [:]
        for (title, win) in Self.pluginWindows(app) {
            if let p = Self.position(win) { s[title] = p }
        }
        saved = s
        SSCLogger.log("Console 플러그인 창 위치 저장: \(s.count)개 " +
                      s.map { "\($0.key)@(\(Int($0.value.x)),\(Int($0.value.y)))" }.joined(separator: " / "),
                      category: .info, level: .warning)
    }

    private func restore() {
        guard AXIsProcessTrusted() else {
            SSCLogger.log("Console 창 복원 건너뜀: 손쉬운 사용 권한 없음", category: .warning, level: .warning)
            return
        }
        guard !saved.isEmpty, let app = Self.consoleApp() else {
            SSCLogger.log("Console 창 복원 건너뜀: 저장된 위치 없음(\(saved.count)) 또는 Console 미실행",
                          category: .info, level: .warning)
            return
        }
        var moved: [String] = []
        for (title, win) in Self.pluginWindows(app) {
            guard let target = saved[title], let cur = Self.position(win) else { continue }
            if abs(cur.x - target.x) <= Self.moveTolerance && abs(cur.y - target.y) <= Self.moveTolerance { continue }
            var pt = target
            if let v = AXValueCreate(.cgPoint, &pt),
               AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, v) == .success {
                moved.append(title)
            }
        }
        guard !moved.isEmpty else {
            SSCLogger.log("Console 창 복원: 위치가 바뀐 창 없음(저장 \(saved.count)개)", category: .info, level: .warning)
            return
        }
        SSCLogger.log("Console 플러그인 창 원위치: \(moved.joined(separator: " / "))", category: .info, level: .warning)
        // 옮긴 뒤 깨진 GUI를 다시 그리게 Floating Windows 숨김→표시
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.toggleGap) {
            guard Self.pressFloatingToggle(app) else {
                SSCLogger.log("Console 'Show/Hide Floating Windows' 메뉴를 찾지 못함", category: .warning, level: .warning)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.toggleGap) {
                _ = Self.pressFloatingToggle(app)
            }
        }
    }

    // MARK: - AX 헬퍼

    private static func consoleApp() -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: consoleBundleID).first
        else { return nil }
        return AXUIElementCreateApplication(app.processIdentifier)
    }

    private static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    /// 플러그인 창 = 제목이 "채널, 슬롯" 형식(예: "EWDX2, Unison", "A MIC S1, Insert 1")이고 본창이 아닌 창
    private static func pluginWindows(_ app: AXUIElement) -> [(String, AXUIElement)] {
        guard let wins = attr(app, kAXWindowsAttribute) as? [AXUIElement] else { return [] }
        return wins.compactMap { w in
            guard let t = attr(w, kAXTitleAttribute) as? String,
                  t.contains(", "), !t.hasPrefix(mainWindowPrefix) else { return nil }
            return (t, w)
        }
    }

    private static func position(_ w: AXUIElement) -> CGPoint? {
        guard let v = attr(w, kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    /// 메뉴 막대에서 "Show/Hide Floating Windows"를 찾아 누른다 (View·Window 어느 쪽이든 첫 항목).
    private static func pressFloatingToggle(_ app: AXUIElement) -> Bool {
        guard let barRef = attr(app, kAXMenuBarAttribute) else { return false }
        let bar = barRef as! AXUIElement
        for menuBarItem in (attr(bar, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            for menu in (attr(menuBarItem, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                for item in (attr(menu, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                    if (attr(item, kAXTitleAttribute) as? String) == floatingMenuTitle {
                        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                    }
                }
            }
        }
        return false
    }
}
