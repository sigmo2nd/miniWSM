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
    /// 0 = 슬립 발화한 상태(재무장 대기 중).
    @Published private(set) var remainingSeconds: Int?

    // MARK: - 내부 상태

    private var timer: Timer?
    private var lastMouseLocation: CGPoint = .zero
    private var hasFiredSleep = false

    /// watcher가 살아있는 구간(start()~stop())에서만 true.
    /// stop() 이후에 지연 실행되는 프레임이 assertion을 되살리는 걸 막는다.
    /// (이 가드가 없으면 watcher를 껐는데도 PreventUserIdleDisplaySleep이
    ///  프로세스 수명 내내 남아 OS 디스플레이 절전이 영구히 막힌다.)
    private var isActive = false

    /// 슬립 발화가 진행 중인 동안 tick() 재진입을 막는다.
    /// 자세한 이유는 fireSleep() 주석 참조.
    private var isFiringSleep = false

    /// OS의 displaysleep을 무력화하기 위한 IOPMAssertion. 0 = 미보유.
    /// watcher 활성 동안 계속 보유하며, 슬립 발화 순간에만 잠깐 놓았다가 곧바로 되찾는다.
    /// 이유는 fireSleep() 주석 참조.
    private var assertionID: IOPMAssertionID = 0

    /// 화면 wake 직후 tick 무력화 구간.
    ///
    /// Apple 문서(IOPMLib.h) 기준 wake 시작부터 하드웨어 준비 완료
    /// (kIOMessageSystemHasPoweredOn)까지 "1~5초 이상"이 걸린다. 기존 2초는
    /// 그 하한에도 못 미쳐서 사실상 무의미했다.
    private var wakeGraceUntil: Date = .distantPast
    private var screenWakeObserver: NSObjectProtocol?
    private static let wakeGraceSeconds: TimeInterval = 5.0

    private init() {}

    // MARK: - 라이프사이클

    func start() {
        guard timer == nil else { return }
        isActive = true
        isFiringSleep = false
        hasFiredSleep = false
        lastMouseLocation = NSEvent.mouseLocation
        remainingSeconds = thresholdSeconds

        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        // OS 자체 displaysleep을 무력화 — 사용자 threshold가 유일한 sleep 주체가 되게.
        // (Cubase는 어차피 idle 카운터 리셋해서 OS displaysleep 발화 안 시키지만, Logic은 발화시킴.)
        acquireAssertion()

        // 화면 wake 옵저버 — wake 직후 grace period 진입 + 래치 해제
        screenWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.wakeGraceUntil = Date().addingTimeInterval(Self.wakeGraceSeconds)
            // wake 직후 마우스 위치 기준 갱신 — wake 과정의 가짜 motion 감지 방지
            self.lastMouseLocation = NSEvent.mouseLocation

            // 키보드/알림/HID tickle로 깨운 경우에도 재무장한다.
            // 마우스 이동(tick의 좌표 비교)만 기다리면, 키보드로 깨우고 마우스를 안 만지는
            // 시나리오에서 hasFiredSleep이 영원히 true로 남는다. 그러면 acquireAssertion()이
            // 다시 호출되지 않아 OS가 제2의 슬립 주체로 승격되고, 사용자가 화면을 쓰는 도중에
            // powerd가 디스플레이를 꺼버린다.
            if self.hasFiredSleep {
                self.hasFiredSleep = false
                self.remainingSeconds = self.thresholdSeconds
                self.acquireAssertion()
                SSCLogger.log("화면 wake로 watcher 재무장", category: .info)
            }

            SSCLogger.log("화면 wake 감지 — \(Int(Self.wakeGraceSeconds))초 grace period", category: .info, level: .debug)
        }

        SSCLogger.log("디스플레이 idle watcher 시작 (threshold: \(Self.formatThreshold(thresholdSeconds)))", category: .info)
    }

    func stop() {
        // isActive를 먼저 내려야, 아직 실행 중인 fireSleep()의 완료 핸들러가
        // assertion을 되살리지 못한다.
        isActive = false
        isFiringSleep = false
        hasFiredSleep = false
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
        // 슬립 발화 진행 중이면 손 안 댐. fireSleep()이 메인 큐를 비우는 사이에
        // 타이머가 다시 돌 수 있으므로 반드시 필요하다.
        if isFiringSleep { return }

        // 화면 wake 직후엔 하드웨어 준비가 안 끝났을 수 있으므로 손 안 댐
        if Date() < wakeGraceUntil { return }

        let current = NSEvent.mouseLocation

        // 마우스 움직였으면: 카운터 리셋 + 슬립 플래그 해제
        if current != lastMouseLocation {
            lastMouseLocation = current
            if hasFiredSleep {
                hasFiredSleep = false
                acquireAssertion()  // 이미 보유 중이면 no-op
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
            fireSleep()
        }
    }

    // MARK: - 디스플레이 슬립 발화

    /// 슬립 발화. 순서가 전부다 — 아래 주석을 읽지 않고 고치지 말 것.
    ///
    /// ## 왜 `hasFiredSleep`을 pmset "전에" 세우나
    /// Process.waitUntilExit()는 현재 런루프를 NSDefaultRunLoopMode로 돌리며 대기한다.
    /// 이 타이머는 .common 모드(= default 포함)로 등록돼 있어서, pmset을 기다리는 동안
    /// tick()이 중첩으로 다시 발화한다. hasFiredSleep을 나중에 세우면 재진입한 tick이
    /// guard를 그냥 통과해 sleepDisplay()를 또 호출하고, 그게 다시 런루프를 돌려서
    /// pmset 프로세스가 재귀적으로 늘어난다. (실측: 2초 대기 중 tick 10회 발화)
    /// isFiringSleep 가드와 백그라운드 큐 이동으로 이중 방어한다.
    ///
    /// ## 왜 발화 직후 assertion을 곧바로 되찾나
    /// PreventUserIdleDisplaySleep을 놓으면 powerd는 그 순간
    /// `com.apple.powermanagement.delayDisplayOff`라는 내부 assertion을
    /// min(pmset displaysleep 설정값, 5분) 타임아웃 + TimeoutActionTurnOff로 무장한다.
    /// 만료 시 powerd는 HID idle 시간을 전혀 보지 않고(PMAssertions.c에서
    /// getTimeSinceLastTickle()은 로그용) dimDisplay()를 발사한다. 이를 막는 유일한
    /// 조건은 그 시점에 누군가 prevent-display-sleep assertion을 잡고 있는 것뿐이다.
    ///
    /// 재획득하지 않으면 그 발사가 (a) 이미 꺼진 화면에 떨어져 WindowServer가
    /// error 1010(kCGErrorInvalidOperation)으로 거부하거나, (b) 사용자가 그 사이
    /// 화면을 깨웠다면 살아있는 디스플레이를 DP 링크 재협상 직후에 꺼버린다.
    /// 실측 로그에서 1010은 정확히 "강제 off 후 재획득 없이 120초 경과" 조건에서만 발생했다.
    ///
    /// 재획득해도 꺼진 화면이 다시 켜지지는 않는다 (IOPMLib.h: PreventUserIdleDisplaySleep은
    /// 이미 꺼진 디스플레이를 켜지 않는다).
    private func fireSleep() {
        SSCLogger.log("Idle \(Self.formatThreshold(thresholdSeconds)) 도달 - 디스플레이 슬립 발화", category: .info)

        hasFiredSleep = true
        isFiringSleep = true
        releaseAssertion()

        DispatchQueue.global(qos: .userInitiated).async {
            let ok = Self.runPmsetDisplaySleepNow()

            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.isFiringSleep = false

                if !ok {
                    // 슬립 실패 → 카운터 되돌려서 다음 사이클에 다시 시도
                    self.hasFiredSleep = false
                    self.remainingSeconds = self.thresholdSeconds
                }

                // 성패와 무관하게 즉시 재획득해서 delayDisplayOff 신관 창을 닫는다.
                self.acquireAssertion()
            }
        }
    }

    /// `/usr/bin/pmset displaysleepnow` 실행. 성공 여부를 stderr로 판정한다.
    ///
    /// Apple Silicon에서 pmset은 SkyLight의 SLSDisplayManagerRequestDisplaysIdle()을
    /// 호출하는데, **실패해도 exit code 0을 반환하고 stderr에만 찍는다.** 따라서
    /// terminationStatus로 판정하면 항상 성공으로 나온다.
    ///
    /// (구버전에 있던 IODisplayWrangler IORequestIdle 폴백 2종은 삭제했다.
    ///  ARM Mac IORegistry에는 :/IOResources/IODisplayWrangler 서비스 자체가 없어서
    ///  IORegistryEntryFromPath가 NULL을 반환하고 조용히 실패한다 — 도달 불가 코드였다.)
    private static func runPmsetDisplaySleepNow() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]

        let errPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = Pipe()

        do {
            try p.run()
            // waitUntilExit 전에 읽는다 — 파이프 버퍼가 차서 생기는 데드락 회피
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()

            let stderrText = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if !stderrText.isEmpty {
                SSCLogger.log("[pmset] 디스플레이 슬립 실패: \(stderrText)", category: .error, level: .error)
                return false
            }
            SSCLogger.log("[pmset] displaysleepnow 성공", category: .info)
            return true
        } catch {
            SSCLogger.log("[pmset] 실행 실패 (샌드박스 차단?): \(error.localizedDescription)", category: .error, level: .error)
            return false
        }
    }

    // MARK: - IOPMAssertion (OS displaysleep 차단)

    private func acquireAssertion() {
        // isActive 가드: stop() 이후 지연 실행되는 프레임이 assertion을 되살리는 걸 막는다.
        guard isActive, assertionID == 0 else { return }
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
}
