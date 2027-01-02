//
//  DisplayWakeSettle.swift
//  miniWSM
//
//  디스플레이 절전 복귀 후 "화면 구성이 안정됐다"는 시점을 한 곳에서 판정해 알린다.
//
//  배경 (2026-12-22~24 winlog 실측, 긴 절전 3회 모두):
//  - wake 후 ~2.5초에 DQHD(USB-C 직결)가 REMOVE → 4K가 단독 main·1920x1080@30Hz →
//    ~5초 뒤 DQHD ADD. 이 구간에 무언가를 하면(OBS 캡처 재시작, 창 이동) 다시 깨진다.
//  - 안정 조건: wake 후 최소 10초 + 마지막 CGDisplay 재구성 후 4초 무변화. 최대 60초 대기.
//
//  사용: NotificationCenter.default 에서 .displaysSettledAfterWake 를 구독.
//  userInfo["sinceWake"]: TimeInterval, userInfo["stable"]: Bool (false = 대기 시간 초과).
//

import Cocoa

extension Notification.Name {
    static let displaysSettledAfterWake = Notification.Name("miniWSM.displaysSettledAfterWake")
}

final class DisplayWakeSettle {
    static let shared = DisplayWakeSettle()

    private static let minDelayAfterWake: TimeInterval = 10
    private static let quietAfterReconfig: TimeInterval = 4
    private static let maxWait: TimeInterval = 60

    /// 디스플레이 재구성 콜백이 마지막으로 온 시각 (메인 스레드에서만 읽고 씀)
    fileprivate static var lastReconfigAt = Date.distantPast

    private var wakeObserver: NSObjectProtocol?
    private var waitTimer: Timer?
    private var reconfigRegistered = false

    func start() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.beginWaiting()
        }
        if !reconfigRegistered {
            CGDisplayRegisterReconfigurationCallback(displayWakeSettleReconfigCallback, nil)
            reconfigRegistered = true
        }
    }

    func stop() {
        if let o = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
            wakeObserver = nil
        }
        if reconfigRegistered {
            CGDisplayRemoveReconfigurationCallback(displayWakeSettleReconfigCallback, nil)
            reconfigRegistered = false
        }
        waitTimer?.invalidate()
        waitTimer = nil
    }

    private func beginWaiting() {
        waitTimer?.invalidate()
        let wakeAt = Date()
        waitTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let now = Date()
            let sinceWake = now.timeIntervalSince(wakeAt)
            let quiet = now.timeIntervalSince(Self.lastReconfigAt)
            let stable = sinceWake >= Self.minDelayAfterWake && quiet >= Self.quietAfterReconfig
            guard stable || sinceWake >= Self.maxWait else { return }
            timer.invalidate()
            self.waitTimer = nil
            SSCLogger.log("디스플레이 안정 판정: wake+\(Int(sinceWake))s" + (stable ? "" : " (대기 초과)"),
                          category: .info, level: .warning)   // warning = 디스크에 남음(info는 금방 사라짐)
            NotificationCenter.default.post(name: .displaysSettledAfterWake, object: nil,
                                            userInfo: ["sinceWake": sinceWake, "stable": stable])
        }
    }
}

/// CGDisplay 재구성 콜백 (C 함수 포인터라 전역). 시각만 기록한다.
private func displayWakeSettleReconfigCallback(_ display: CGDirectDisplayID,
                                               _ flags: CGDisplayChangeSummaryFlags,
                                               _ userInfo: UnsafeMutableRawPointer?) {
    DispatchQueue.main.async { DisplayWakeSettle.lastReconfigAt = Date() }
}
