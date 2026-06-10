//
//  IdleDisplaySleeper.swift
//  miniWSM
//
//  마우스 위치를 1초마다 폴링해서 사용자가 일정 시간 자리를 비우면
//  디스플레이를 강제로 슬립시킨다. 트레이에 카운트다운(MM:SS)을 표시.
//
//  배경: Cubase는 합성 HID 이벤트로 OS의 idle 카운터를 계속 리셋해서
//  macOS 기본 디스플레이 절전이 발동하지 않는다. Cubase는 마우스 커서는
//  움직이지 않으므로 마우스 위치 변화를 idle 신호로 사용한다.
//

import Cocoa
import Combine
import IOKit
import IOKit.pwr_mgt

class IdleDisplaySleeper: ObservableObject {
    static let shared = IdleDisplaySleeper()

    // MARK: - 설정 (UserDefaults 영구 저장)

    private let enabledKey = "idleSleepEnabled"
    private let thresholdKey = "idleSleepThresholdSeconds"
    private let defaultThresholdSeconds = 1800  // 30분

    var thresholdSeconds: Int {
        get {
            let v = UserDefaults.standard.integer(forKey: thresholdKey)
            return v > 0 ? v : defaultThresholdSeconds
        }
        set {
            UserDefaults.standard.set(newValue, forKey: thresholdKey)
        }
    }

    /// "5초" / "30초" / "1분" / "10분" 식 표시 문자열
    static func formatThreshold(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)초" }
        return "\(seconds / 60)분"
    }

    var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            newValue ? start() : stop()
        }
    }

    // MARK: - 외부 관찰용 상태

    /// 슬립까지 남은 초. nil = 비활성화 상태.
    /// 0 = 슬립 발화한 상태(마우스 움직임 대기 중).
    @Published private(set) var remainingSeconds: Int?

    // MARK: - 내부 상태

    private var timer: Timer?
    private var lastMouseLocation: CGPoint = .zero
    private var hasFiredSleep = false

    /// OS의 displaysleep을 무력화하기 위한 IOPMAssertion. 0 = 미보유.
    /// watcher 활성 + 아직 sleep 발화 전인 동안만 잡고 있음 → 사용자 threshold가 유일한 sleep 주체.
    private var assertionID: IOPMAssertionID = 0

    /// 화면 wake 직후 OS scene 시스템 안정화 전까지 tick 무력화.
    /// 회귀 원인: wake 시점에 acquireAssertion + @Published 발행 → status bar redraw가
    /// macOS scene 시스템과 race → 디스플레이 깜빡임 + FBSWorkspaceScenesClient 에러 로그.
    private var wakeGraceUntil: Date = .distantPast
    private var screenWakeObserver: NSObjectProtocol?
    private static let wakeGraceSeconds: TimeInterval = 2.0

    private init() {}

    // MARK: - 라이프사이클

    func start() {
        guard timer == nil else { return }
        lastMouseLocation = NSEvent.mouseLocation
        hasFiredSleep = false
        remainingSeconds = thresholdSeconds

        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        // OS 자체 displaysleep을 무력화 — 사용자 threshold가 유일한 sleep 주체가 되게.
        // (Cubase는 어차피 idle 카운터 리셋해서 OS displaysleep 발화 안 시키지만, Logic은 발화시킴.)
        acquireAssertion()

        // 화면 wake 옵저버 — wake 직후 grace period 진입
        screenWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.wakeGraceUntil = Date().addingTimeInterval(Self.wakeGraceSeconds)
            // wake 직후 마우스 위치 기준 갱신 — wake 과정의 가짜 motion 감지 방지
            self.lastMouseLocation = NSEvent.mouseLocation
            SSCLogger.log("화면 wake 감지 — \(Int(Self.wakeGraceSeconds))초 grace period", category: .info, level: .debug)
        }

        SSCLogger.log("디스플레이 idle watcher 시작 (threshold: \(Self.formatThreshold(thresholdSeconds)))", category: .info)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        releaseAssertion()
        remainingSeconds = nil
        if let o = screenWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
            screenWakeObserver = nil
        }
        SSCLogger.log("디스플레이 idle watcher 중지", category: .info)
    }

    /// threshold 변경 시 카운터 리셋 + 재시작
    func reload() {
        guard isEnabled else { return }
        stop()
        start()
    }

    // MARK: - 폴링 로직 (1초 단위)

    private func tick() {
        // 화면 wake 직후엔 OS scene 시스템 안정화 전이므로 손 안 댐
        // (acquireAssertion + @Published 발행이 wake와 race 시 디스플레이 깜빡임 발생)
        if Date() < wakeGraceUntil { return }

        let current = NSEvent.mouseLocation

        // 마우스 움직였으면: 카운터 리셋 + 슬립 플래그 해제
        if current != lastMouseLocation {
            lastMouseLocation = current
            if hasFiredSleep {
                hasFiredSleep = false
                acquireAssertion()  // 다시 OS displaysleep 차단
                SSCLogger.log("마우스 활동 감지 - watcher 재무장", category: .debug, level: .debug)
            }
            remainingSeconds = thresholdSeconds
            return
        }

        // 이미 슬립 발화했으면 카운터 그대로 두고 대기
        guard !hasFiredSleep else { return }

        // 마우스 그대로 → 1초 차감
        let newRemaining = max(0, (remainingSeconds ?? 0) - 1)
        remainingSeconds = newRemaining

        if newRemaining == 0 {
            // assertion 풀어서 OS도 sleep 허용 가능 상태로 만든 뒤 강제 sleep 호출
            releaseAssertion()
            sleepDisplay()
            hasFiredSleep = true
        }
    }

    // MARK: - IOPMAssertion (OS displaysleep 차단)

    private func acquireAssertion() {
        guard assertionID == 0 else { return }
        let reason = "miniWSM idle watcher — \(Self.formatThreshold(thresholdSeconds)) threshold 사용 중"
        let r = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &assertionID
        )
        if r == kIOReturnSuccess {
            SSCLogger.log("IOPM assertion 잡음 (OS displaysleep 차단)", category: .info, level: .debug)
        } else {
            SSCLogger.log("IOPM assertion 생성 실패 (return=\(r))", category: .warning)
            assertionID = 0
        }
    }

    private func releaseAssertion() {
        guard assertionID != 0 else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        SSCLogger.log("IOPM assertion 해제", category: .info, level: .debug)
    }

    // MARK: - 디스플레이 슬립 발화

    /// 디스플레이 슬립을 여러 경로로 시도. 첫 번째 성공한 방법에서 멈춤.
    /// Apple Silicon에서는 IODisplayWrangler IORequestIdle이 kern_return=0을 반환해도
    /// 실제로 슬립 안 시키는 stub이므로 pmset을 우선 시도.
    private func sleepDisplay() {
        SSCLogger.log("Idle \(Self.formatThreshold(thresholdSeconds)) 도달 - 디스플레이 슬립 발화 시도", category: .info)

        if trySleepViaPmset() { return }
        if trySleepViaMatching() { return }
        if trySleepViaRegistryPath() { return }

        SSCLogger.log("모든 디스플레이 슬립 방법 실패.", category: .error)
    }

    /// Method 1: IOServiceMatching("IODisplayWrangler") + IORequestIdle
    private func trySleepViaMatching() -> Bool {
        let svc = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("IODisplayWrangler")
        )
        guard svc != 0 else {
            SSCLogger.log("[m1:matching] IODisplayWrangler 서비스 못 찾음", category: .warning)
            return false
        }
        defer { IOObjectRelease(svc) }
        let r = IORegistryEntrySetCFProperty(svc, "IORequestIdle" as CFString, kCFBooleanTrue)
        SSCLogger.log("[m1:matching] IORequestIdle set kern_return=\(r)", category: .info)
        return r == KERN_SUCCESS
    }

    /// Method 2: IORegistryEntryFromPath (pmset 내부 구현과 동일)
    private func trySleepViaRegistryPath() -> Bool {
        let entry = IORegistryEntryFromPath(
            kIOMainPortDefault,
            "IOService:/IOResources/IODisplayWrangler"
        )
        guard entry != 0 else {
            SSCLogger.log("[m2:path] IODisplayWrangler 경로 못 찾음", category: .warning)
            return false
        }
        defer { IOObjectRelease(entry) }
        let r = IORegistryEntrySetCFProperty(entry, "IORequestIdle" as CFString, kCFBooleanTrue)
        SSCLogger.log("[m2:path] IORequestIdle set kern_return=\(r)", category: .info)
        return r == KERN_SUCCESS
    }

    /// Method 3: /usr/bin/pmset displaysleepnow (샌드박스 비활성화 상태에서만 작동)
    private func trySleepViaPmset() -> Bool {
        let p = Process()
        p.launchPath = "/usr/bin/pmset"
        p.arguments = ["displaysleepnow"]
        do {
            try p.run()
            p.waitUntilExit()
            let ok = (p.terminationStatus == 0)
            SSCLogger.log("[m3:pmset] 종료 상태=\(p.terminationStatus)", category: .info)
            return ok
        } catch {
            SSCLogger.log("[m3:pmset] 실행 실패 (샌드박스 차단?): \(error.localizedDescription)", category: .warning)
            return false
        }
    }
}
