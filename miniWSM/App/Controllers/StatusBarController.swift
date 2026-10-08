//
//  StatusBarController.swift
//  miniWSM
//
//  Created by Sieg on 4/26/25.
//

import Cocoa
import SwiftUI
import Combine

// MARK: - 상태바 컨트롤러
class StatusBarController {
    private var statusItem: NSStatusItem
    private var popover: NSPopover
    private var monitor: DeviceStatusMonitor
    var customView: StatusBarView?
    private var cancellables = Set<AnyCancellable>()
    
    // 테스트 메뉴 표시 여부
    private var showTestMenu = false
    
    // 배터리 시뮬레이션 관련 변수
    var batterySimulationActive = false // 접근자 추가
    private var simulationTimer: Timer?
    private var simulationLevel = 100
    private var simulationMicStatuses: [MicStatus] = []
    
    // 현재 시간을 문자열로 반환하는 함수
    private func currentTimeString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: Date())
    }
    
    init(popover: NSPopover, monitor: DeviceStatusMonitor) {
        self.popover = popover
        self.monitor = monitor
        
        // 상태바 아이템 생성 - 가변 길이로 설정
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        
        // 커스텀 뷰 설정
        configureStatusBarView()
        
        // 테스트 메뉴 표시 상태 로드
        showTestMenu = UserDefaults.standard.bool(forKey: "showTestMenu")
        
        // 메뉴 설정
        configureMenu()
        
        // 상태 업데이트 구독
        setupBindings()

        // 디스플레이 idle 카운트다운 구독
        setupIdleCountdownBinding()
        
        // 초기 시뮬레이션 마이크 상태 설정
        setupSimulationMicStatuses()
        
        // 테스트 메뉴 토글 알림 구독
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleTestMenuToggled(_:)),
            name: NSNotification.Name("TestMenuToggled"),
            object: nil
        )
    }
    
    deinit {
        // 알림 관찰자 제거
        NotificationCenter.default.removeObserver(self)
        simulationTimer?.invalidate()
        simulationTimer = nil
        cancellables.forEach { $0.cancel() }
        cancellables.removeAll()
    }
    
    // 모니터 참조 업데이트 (설정 변경 시 사용)
    func updateMonitor(_ newMonitor: DeviceStatusMonitor) {
        // 기존 구독 취소
        cancellables.forEach { $0.cancel() }
        cancellables.removeAll()
        
        // 새 모니터로 교체
        monitor = newMonitor

        // 바인딩 재설정
        setupBindings()
        setupIdleCountdownBinding()
    }
    
    // 테스트 메뉴 토글 처리 메소드
    @objc func handleTestMenuToggled(_ notification: Notification) {
        if let userInfo = notification.userInfo,
           let showMenu = userInfo["showTestMenu"] as? Bool {
            // 테스트 메뉴 표시 상태 업데이트
            showTestMenu = showMenu
            
            // 메뉴만 재구성 (statusItem은 그대로 유지)
            DispatchQueue.main.async { [weak self] in
                self?.configureMenu()
            }
        }
    }
    
    private func setupIdleCountdownBinding() {
        IdleDisplaySleeper.shared.$remainingSeconds
            .receive(on: RunLoop.main)
            .sink { [weak self] seconds in
                self?.customView?.updateIdleCountdown(seconds)
            }
            .store(in: &cancellables)

        // UADChannelMuter 상태 변화 (디스커버리 진행 / Bypass 라이브 동기화) → 메뉴 리빌드
        UADChannelMuter.shared.objectWillChange
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] in
                self?.configureMenu()
            }
            .store(in: &cancellables)

        // UADConfigStore 변화 (설정창에서 채널 토글) → 모니터링 재실행 + 메뉴 리빌드
        UADConfigStore.shared.objectWillChange
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] in
                UADChannelMuter.shared.startMonitoring()
                self?.configureMenu()
            }
            .store(in: &cancellables)
    }

    private func setupBindings() {
        // 마이크 상태 변경 구독
        monitor.$micStatuses
            .receive(on: RunLoop.main)
            .sink { [weak self] micStatuses in
                guard let self = self, let customView = self.customView else { return }
                
                // 시뮬레이션 모드에서는 업데이트 무시
                if self.batterySimulationActive {
                    return
                }
                
                // 경고 상태 계산
                let hasWarning = micStatuses.contains { $0.warning }
                
                // 사이클 성공 여부 확인
                let hasError = !(self.monitor.lastCycleSuccessful)
                
                // 상태바 뷰 업데이트
                customView.update(with: micStatuses, warning: hasWarning, error: hasError)
            }
            .store(in: &cancellables)
    }
    
    private func configureStatusBarView() {
        guard let button = statusItem.button else { return }
        
        // 버튼의 기본 이미지 제거
        button.image = nil
        
        // 커스텀 뷰 생성
        let statusBarView = StatusBarView(frame: button.bounds)
        statusBarView.autoresizingMask = [.width, .height] // 자동 리사이징 설정
        
        // 버튼에 커스텀 뷰 추가
        button.subviews.forEach { $0.removeFromSuperview() } // 기존 서브뷰 제거
        button.frame.size.height = 20
        button.addSubview(statusBarView)
        
        // 버튼 설정 - 우클릭과 좌클릭 모두 처리
        button.action = #selector(handleButtonClick(_:))
        button.target = self
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        
        // 커스텀 뷰 참조 저장
        self.customView = statusBarView
    }
    
    private func configureMenu() {
        let menu = NSMenu()

        // ─────────────  디스플레이 절전  ─────────────
        let sleepEnabled = IdleDisplaySleeper.shared.isEnabled
        let currentThreshold = IdleDisplaySleeper.shared.thresholdSeconds
        let sleepMenu = NSMenu()

        let offItem = NSMenuItem(
            title: "안함",
            action: #selector(setIdleSleepThreshold(_:)),
            keyEquivalent: ""
        )
        offItem.tag = 0
        offItem.target = self
        offItem.state = sleepEnabled ? .off : .on
        sleepMenu.addItem(offItem)

        sleepMenu.addItem(NSMenuItem.separator())

        let testValuesSec = [5, 30, 60]
        let prodValuesSec = [600, 1200, 1800]
        for sec in testValuesSec {
            let item = NSMenuItem(
                title: IdleDisplaySleeper.formatThreshold(sec),
                action: #selector(setIdleSleepThreshold(_:)),
                keyEquivalent: ""
            )
            item.tag = sec; item.target = self
            item.state = (sleepEnabled && sec == currentThreshold) ? .on : .off
            sleepMenu.addItem(item)
        }
        sleepMenu.addItem(NSMenuItem.separator())
        for sec in prodValuesSec {
            let item = NSMenuItem(
                title: IdleDisplaySleeper.formatThreshold(sec),
                action: #selector(setIdleSleepThreshold(_:)),
                keyEquivalent: ""
            )
            item.tag = sec; item.target = self
            item.state = (sleepEnabled && sec == currentThreshold) ? .on : .off
            sleepMenu.addItem(item)
        }

        // 부모 항목 제목에 현재 상태 표시
        let parentTitle: String = sleepEnabled
            ? "자동 슬립 — \(IdleDisplaySleeper.formatThreshold(currentThreshold))"
            : "자동 슬립 — 안함"
        let sleepParent = NSMenuItem(title: parentTitle, action: nil, keyEquivalent: "")
        sleepParent.submenu = sleepMenu
        menu.addItem(sleepParent)

        menu.addItem(NSMenuItem.separator())

        // ─────────────  UAD 채널  ─────────────
        addUADChannelRows(to: menu)

        menu.addItem(NSMenuItem.separator())

        // ─────────────  설정 서브메뉴  ─────────────
        let settingsMenu = NSMenu()

        let deviceManagerItem = NSMenuItem(
            title: "무선장치 설정…",
            action: #selector(openDeviceManager),
            keyEquivalent: "d"
        )
        deviceManagerItem.target = self
        settingsMenu.addItem(deviceManagerItem)

        let uadSettingsItem = NSMenuItem(
            title: "뮤트채널 설정…",
            action: #selector(openUADSettings),
            keyEquivalent: ""
        )
        uadSettingsItem.target = self
        settingsMenu.addItem(uadSettingsItem)

        let uadInsertsItem = NSMenuItem(
            title: "인서트 8칸…",
            action: #selector(openUADInserts),
            keyEquivalent: ""
        )
        uadInsertsItem.target = self
        settingsMenu.addItem(uadInsertsItem)

        settingsMenu.addItem(NSMenuItem.separator())

        let helpItem = NSMenuItem(
            title: "Cubase 연동 안내…",
            action: #selector(openCubaseHelp),
            keyEquivalent: ""
        )
        helpItem.target = self
        settingsMenu.addItem(helpItem)

        let settingsParent = NSMenuItem(title: "설정", action: nil, keyEquivalent: "")
        settingsParent.submenu = settingsMenu
        menu.addItem(settingsParent)

        menu.addItem(NSMenuItem.separator())

        // ─────────────  디버그/테스트 (showTestMenu 활성 시만)  ─────────────
        if showTestMenu {
            let uadDebugItems: [(String, Selector)] = [
                ("UAD: 연결",                  #selector(uadConnect)),
                ("UAD: 연결 해제",              #selector(uadDisconnect)),
                ("UAD: /devices 조회",         #selector(uadGetDevices)),
                ("UAD: send 구조 탐색",         #selector(uadProbeSendStructure)),
                ("UAD: 6 send 이름 조회",       #selector(uadProbeAllSendNames)),
                ("UAD: AUX 1 Bypass 토글",     #selector(uadToggleAux1Bypass)),
                ("UAD: dev 0 outputs 구조 조회", #selector(uadProbeOutputs)),
                ("UAD: Tempo path 탐색",       #selector(uadProbeTempo)),
            ]
            for (title, action) in uadDebugItems {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }

            menu.addItem(NSMenuItem.separator())

            let toggleSimulationItem = NSMenuItem(title: "배터리 시뮬레이션", action: #selector(toggleBatterySimulation), keyEquivalent: "b")
            toggleSimulationItem.target = self
            menu.addItem(toggleSimulationItem)

            let toggleChargingItem = NSMenuItem(title: "충전 상태 변경", action: #selector(toggleChargingState), keyEquivalent: "c")
            toggleChargingItem.target = self
            menu.addItem(toggleChargingItem)

            let batteryLevelsMenu = NSMenu()
            let batteryLevelsItem = NSMenuItem(title: "배터리 레벨 설정", action: nil, keyEquivalent: "")
            batteryLevelsItem.submenu = batteryLevelsMenu
            for level in stride(from: 0, through: 100, by: 10) {
                let levelItem = NSMenuItem(title: "\(level)%", action: #selector(setBatteryLevelFromMenu(_:)), keyEquivalent: "")
                levelItem.tag = level
                levelItem.target = self
                batteryLevelsMenu.addItem(levelItem)
            }
            menu.addItem(batteryLevelsItem)

            menu.addItem(NSMenuItem.separator())
        }

        menu.addItem(NSMenuItem(title: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        
        // 상태바 아이템에 메뉴 할당
        statusItem.menu = menu
        
        SSCLogger.log("메뉴 설정 완료 (테스트 메뉴 \(showTestMenu ? "표시" : "숨김"))", category: .info, level: .debug)
    }
    
    @objc func handleButtonClick(_ sender: NSStatusBarButton) {
        // 현재 이벤트 가져오기
        guard let event = NSApp.currentEvent else { return }
        
        if event.type == .rightMouseUp {
            // 우클릭은 메뉴 표시
            statusItem.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: sender)
        } else {
            // 좌클릭은 팝오버 표시/숨김
            togglePopover(sender)
        }
    }
    
    // MARK: - 배터리 시뮬레이션 관련 메서드
    
    // 시뮬레이션 마이크 상태 초기화
    private func setupSimulationMicStatuses() {
        // 마이크 1: 일반 상태
        let mic1 = MicStatus(
            id: 0,
            name: "마이크 1",
            batteryPercentage: 100,
            signalStrength: 85,
            batteryRuntime: 360, // 6시간
            warning: false,
            state: .active
        )
        
        // 마이크 2: 충전 중 상태
        let mic2 = MicStatus(
            id: 1,
            name: "마이크 2",
            batteryPercentage: 65,
            signalStrength: 0,
            batteryRuntime: 0,
            warning: false,
            state: .charging
        )
        
        simulationMicStatuses = [mic1, mic2]
    }
    
    // 배터리 시뮬레이션 토글
    @objc func toggleBatterySimulation() {
        SSCLogger.log("배터리 시뮬레이션 토글", category: .battery)
        batterySimulationActive = !batterySimulationActive
        
        if batterySimulationActive {
            // 시뮬레이션 시작
            startBatterySimulation()
        } else {
            // 시뮬레이션 중지
            stopBatterySimulation()
            
            // 일반 모니터링으로 복귀
            monitor.startMonitoring()
        }
    }
    
    // 배터리 시뮬레이션 시작
    private func startBatterySimulation() {
        SSCLogger.log("배터리 시뮬레이션 시작", category: .battery)
        
        // 일반 모니터링 중지
        monitor.stopMonitoring()
        
        // 시뮬레이션 초기화
        simulationLevel = 100
        setupSimulationMicStatuses()
        
        // 상태바 업데이트
        updateSimulationStatus()
        
        // 타이머 시작 (3초마다 배터리 5% 감소) — closure 기반으로 강한 참조 방지
        simulationTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.decreaseBatteryLevel()
        }
    }
    
    // 배터리 시뮬레이션 중지
    func stopBatterySimulation() {
        SSCLogger.log("배터리 시뮬레이션 중지", category: .battery)
        
        // 타이머 중지 및 정리
        simulationTimer?.invalidate()
        simulationTimer = nil
        batterySimulationActive = false
        
        // 시뮬레이션 데이터 정리
        simulationMicStatuses.removeAll()
    }
    
    // 배터리 감소 처리
    @objc private func decreaseBatteryLevel() {
        // 배터리 레벨 감소 (5% 단위)
        simulationLevel = max(0, simulationLevel - 5)
        
        SSCLogger.log("시뮬레이션 배터리 감소: \(simulationLevel)%", category: .battery, level: .debug)
        
        // 상태 업데이트
        updateSimulationMicStatus()
        
        // 배터리가 0이 되면 타이머 중지
        if simulationLevel <= 0 {
            simulationTimer?.invalidate()
        }
    }
    
    // 시뮬레이션 마이크 상태 업데이트
    private func updateSimulationMicStatus() {
        // 마이크 1 (활성 상태) 업데이트
        if var mic1 = simulationMicStatuses.first(where: { $0.id == 0 }) {
            // 충전 중이 아닐 때만 배터리 레벨 업데이트
            if mic1.state != .charging {
                mic1.batteryPercentage = simulationLevel
                
                // 배터리 런타임 업데이트 (배터리 퍼센트에 비례)
                mic1.batteryRuntime = simulationLevel * 4 // 100%일 때 약 6.6시간 (400분)
                
                // 배터리 20% 이하일 때 경고 표시
                mic1.warning = simulationLevel <= 20
                
                // 배터리 0%일 때 연결 해제 상태로 변경
                if simulationLevel <= 0 {
                    mic1.state = .disconnected
                    mic1.batteryRuntime = 0
                    mic1.signalStrength = 0
                }
                
                // 업데이트된 상태 반영
                if let index = simulationMicStatuses.firstIndex(where: { $0.id == 0 }) {
                    simulationMicStatuses[index] = mic1
                }
            }
        }
        
        // 상태바 업데이트
        updateSimulationStatus()
    }
    
    // 시뮬레이션 상태 UI 업데이트
    private func updateSimulationStatus() {
        // 경고 상태 확인
        let hasWarning = simulationMicStatuses.contains { $0.warning }
        
        // 상태바 업데이트
        customView?.update(with: simulationMicStatuses, warning: hasWarning, error: false)
        
        // 모니터 객체도 업데이트 (팝오버 표시용)
        monitor.micStatuses = simulationMicStatuses
        monitor.objectWillChange.send()
    }
    
    // 메뉴에서 배터리 레벨 설정 - NSMenuItem용 메서드
    @objc func setBatteryLevelFromMenu(_ sender: NSMenuItem) {
        let level = sender.tag
        setBatteryLevel(level)
    }
    
    // 배터리 레벨 설정 (외부에서 호출 가능)
    func setBatteryLevel(_ level: Int) {
        simulationLevel = level
        
        SSCLogger.log("배터리 레벨 설정: \(level)%", category: .battery)
        
        // 시뮬레이션이 활성화되어 있지 않으면 활성화
        if !batterySimulationActive {
            toggleBatterySimulation()
        } else {
            // 이미 활성화되어 있으면 상태만 업데이트
            updateSimulationMicStatus()
        }
    }
    
    // 충전 상태 토글
    @objc func toggleChargingState() {
        SSCLogger.log("충전 상태 토글 시도", category: .battery)
        
        // 시뮬레이션이 활성화되어 있지 않으면 활성화
        if !batterySimulationActive {
            SSCLogger.log("배터리 시뮬레이션 먼저 활성화", category: .battery)
            toggleBatterySimulation()
        }
        
        // 마이크 1의 충전 상태 토글
        if var mic1 = simulationMicStatuses.first(where: { $0.id == 0 }) {
            // 상태 토글
            mic1.state = mic1.state == .charging ? .active : .charging
            
            // 충전 중이면 배터리 런타임 0으로 설정
            if mic1.state == .charging {
                mic1.batteryRuntime = 0
                mic1.signalStrength = 0
            } else {
                mic1.batteryRuntime = simulationLevel * 4
                mic1.signalStrength = 85
            }
            
            // 업데이트된 상태 반영
            if let index = simulationMicStatuses.firstIndex(where: { $0.id == 0 }) {
                simulationMicStatuses[index] = mic1
            }
            
            SSCLogger.log("충전 상태 토글 완료: \(mic1.state.description)", category: .battery)
            
            // 상태바 업데이트
            updateSimulationStatus()
        }
    }
    
    // MARK: - 디스플레이 idle watcher 메뉴 액션

    @objc func setIdleSleepThreshold(_ sender: NSMenuItem) {
        if sender.tag == 0 {
            // "안함" 선택 → 비활성화
            IdleDisplaySleeper.shared.isEnabled = false
        } else {
            IdleDisplaySleeper.shared.thresholdSeconds = sender.tag
            if IdleDisplaySleeper.shared.isEnabled {
                IdleDisplaySleeper.shared.reload()
            } else {
                IdleDisplaySleeper.shared.isEnabled = true
            }
        }
        configureMenu()
    }

    @objc func openCubaseHelp() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        let wc = CubaseHelpWindowController.shared()
        wc.showWindow(nil)
        wc.window?.makeKeyAndOrderFront(nil)
        wc.window?.orderFrontRegardless()
    }

    @objc func openUADSettings() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        let wc = UADSettingsWindowController.shared()
        wc.showWindow(nil)
        wc.window?.makeKeyAndOrderFront(nil)
        wc.window?.orderFrontRegardless()
    }

    @objc func openUADInserts() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        let wc = UADInsertsWindowController.shared()
        wc.showWindow(nil)
        wc.window?.makeKeyAndOrderFront(nil)
        wc.window?.orderFrontRegardless()
    }

    // MARK: - UAD Console TCP 디버그 액션 (개발 단계)

    @objc func uadConnect() {
        UADConsoleClient.shared.connect()
    }

    @objc func uadDisconnect() {
        UADConsoleClient.shared.disconnect()
    }

    @objc func uadToggleChannelMute(_ sender: NSMenuItem) {
        guard let chId = sender.representedObject as? String,
              let channel = UADChannelMuter.allChannels.first(where: { $0.id == chId }) else { return }
        UADChannelMuter.shared.toggleTrueMute(channel)
        // SwiftUI row가 muter를 직접 관찰 — 메뉴 재구성 불필요
    }

    @objc func uadToggleAllNonHandhelds() {
        UADChannelMuter.shared.toggleAllNonHandhelds()
    }

    // MARK: - UAD 채널 row 생성

    private func addUADChannelRows(to menu: NSMenu) {
        // 모니터링할 채널이 하나도 없으면 안내만 표시
        if UADChannelMuter.allChannels.isEmpty {
            let hint = NSMenuItem(
                title: "UAD 채널 설정에서 모니터링할 채널을 선택하세요",
                action: #selector(openUADSettings),
                keyEquivalent: ""
            )
            hint.target = self
            hint.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
            menu.addItem(hint)
            return
        }

        // 디바이스별로 그룹핑
        let grouped = Dictionary(grouping: UADChannelMuter.allChannels, by: { $0.deviceId })
        for deviceId in grouped.keys.sorted() {
            // Interface 헤더
            let header = NSMenuItem(title: UADChannelMuter.interfaceLabel(deviceId: deviceId), action: nil, keyEquivalent: "")
            header.isEnabled = false
            header.attributedTitle = NSAttributedString(
                string: UADChannelMuter.interfaceLabel(deviceId: deviceId),
                attributes: [
                    .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
                    .foregroundColor: NSColor.tertiaryLabelColor
                ]
            )
            menu.addItem(header)

            for ch in grouped[deviceId] ?? [] {
                // 상태(점/체크)는 SwiftUI row가 muter를 직접 관찰해서 그림 → 여기선 라벨 split만

                // 스테레오 링크 채널은 2 row로 분리 (라벨은 "/" 로 split)
                let parts: [String] = {
                    if ch.inputIds.count <= 1 { return [ch.label] }
                    let split = ch.label.split(separator: "/").map { String($0).trimmingCharacters(in: .whitespaces) }
                    return split.count == ch.inputIds.count
                        ? split
                        : ch.inputIds.map { "Input \($0 + 1)" }
                }()

                for (idx, _) in ch.inputIds.enumerated() {
                    let item = NSMenuItem()
                    item.target = self
                    item.action = #selector(uadToggleChannelMute(_:))
                    item.representedObject = ch.id

                    let displayLabel = idx < parts.count ? parts[idx] : ch.label
                    let position: UADChannelRowView.StereoLink =
                        ch.inputIds.count > 1 ? (idx == 0 ? .top : .bottom) : .none

                    // SwiftUI view가 @ObservedObject로 muter 직접 관찰 → 메뉴 열린 채로도 실시간 갱신
                    let row = UADChannelRowView(
                        channel: ch,
                        label: displayLabel,
                        stereoLink: position
                    )
                    let host = ClickableHostingView(rootView: row)
                    host.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
                    item.view = host

                    menu.addItem(item)
                }
            }
        }

        // 피드백방지 토글 — 자동 mute 대상이 1개 이상일 때만 노출 (SwiftUI live)
        if !UADChannelMuter.nonHandhelds.isEmpty {
            let fbItem = NSMenuItem()
            fbItem.target = self
            fbItem.action = #selector(uadToggleAllNonHandhelds)
            let host = ClickableHostingView(rootView: UADFeedbackPreventionRowView())
            host.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            fbItem.view = host
            menu.addItem(fbItem)
        }

        // Tempo bridge 토글 — SwiftUI live row (피드백방지와 동일 layout)
        let tempoItem = NSMenuItem()
        tempoItem.target = self
        tempoItem.action = #selector(toggleTempoBridge)
        let tempoHost = ClickableHostingView(rootView: UADTempoBridgeRowView())
        tempoHost.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        tempoItem.view = tempoHost
        menu.addItem(tempoItem)

        // MIDI 소스 선택 submenu — 두 DAW 동시 송신 시 한 쪽만 listen
        let sourceMenu = NSMenu()
        let currentSource = UADTempoBridge.shared.selectedSourceName
        let allItem = NSMenuItem(title: "전체 (모두 listen)", action: #selector(setTempoSource(_:)), keyEquivalent: "")
        allItem.target = self
        allItem.representedObject = "" as NSString  // 빈 문자열 = nil 의미
        allItem.state = (currentSource == nil) ? .on : .off
        sourceMenu.addItem(allItem)
        sourceMenu.addItem(NSMenuItem.separator())
        let sources = UADTempoBridge.availableSourceNames()
        if sources.isEmpty {
            let none = NSMenuItem(title: "(MIDI 소스 없음)", action: nil, keyEquivalent: "")
            none.isEnabled = false
            sourceMenu.addItem(none)
        } else {
            for name in sources {
                let it = NSMenuItem(title: name, action: #selector(setTempoSource(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = name as NSString
                it.state = (currentSource == name) ? .on : .off
                sourceMenu.addItem(it)
            }
        }
        let sourceParent = NSMenuItem(
            title: "Tempo 소스 — \(currentSource ?? "전체")",
            action: nil,
            keyEquivalent: ""
        )
        sourceParent.submenu = sourceMenu
        menu.addItem(sourceParent)

        // send 스냅샷 저장 — SwiftUI row (다른 항목과 동일 layout)
        let snapshotItem = NSMenuItem()
        snapshotItem.target = self
        snapshotItem.action = #selector(uadCaptureSnapshot)
        let snapshotHost = ClickableHostingView(rootView: UADSnapshotRowView())
        snapshotHost.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        snapshotItem.view = snapshotHost
        // 스냅샷 저장은 1회성 액션 — 클릭 후 메뉴 닫음
        snapshotHost.dismissesMenuOnClick = true
        menu.addItem(snapshotItem)
    }

    @objc func uadCaptureSnapshot() {
        UADChannelMuter.shared.captureSnapshotForAllMonitored()
    }

    @objc func toggleTempoBridge() {
        UADTempoBridge.shared.isEnabled.toggle()
    }

    @objc func setTempoSource(_ sender: NSMenuItem) {
        let name = sender.representedObject as? String ?? ""
        UADTempoBridge.shared.selectedSourceName = name.isEmpty ? nil : name
        configureMenu()
    }

    @objc func uadReadTempo() {
        UADConsoleClient.shared.get("/Tempo") { result in
            if case .success(let json) = result,
               let data = json["data"] as? [String: Any] {
                let val = (data["value"]) ?? "(no value)"
                let type = (data["type"]) ?? "?"
                SSCLogger.log("UAD /Tempo: value=\(val) type=\(type) full=\(data)", category: .info)
            } else {
                SSCLogger.log("UAD /Tempo 조회 실패: \(result)", category: .warning)
            }
        }
    }

    @objc func uadWriteTempo120() {
        SSCLogger.log("UAD: Tempo set 120 시도", category: .info)
        UADConsoleClient.shared.set("/Tempo/value", value: "120")
    }

    /// Tempo 관련 path 탐색 — root + 후보 경로 일괄 조회, tempo/bpm/sync 키 하이라이트
    @objc func uadProbeTempo() {
        let client = UADConsoleClient.shared

        // 1. Root 디렉토리 — 어떤 children이 있는지
        client.get("/") { result in
            if case .success(let json) = result,
               let data = json["data"] as? [String: Any] {
                let kids = (data["children"] as? [String: Any])?.keys.sorted() ?? []
                let props = (data["properties"] as? [String: Any])?.keys.sorted() ?? []
                SSCLogger.log("UAD root children=\(kids) properties=\(props)", category: .info)
            }
        }

        // 2. device 0 의 모든 properties + children에서 tempo/bpm/sync 키 찾기
        client.get("/devices/0") { result in
            guard case .success(let json) = result,
                  let data = json["data"] as? [String: Any] else { return }
            let props = (data["properties"] as? [String: Any]) ?? [:]
            let kids = (data["children"] as? [String: Any])?.keys.sorted() ?? []
            let matching = props.keys.filter {
                let l = $0.lowercased()
                return l.contains("tempo") || l.contains("bpm") || l.contains("sync") || l.contains("clock")
            }.sorted()
            SSCLogger.log("UAD /devices/0 children: \(kids)", category: .info)
            if !matching.isEmpty {
                SSCLogger.log("UAD /devices/0 tempo/sync 후보 properties: \(matching)", category: .success)
                for key in matching {
                    if let dict = props[key] as? [String: Any], let v = dict["value"] {
                        SSCLogger.log("    \(key) = \(v)", category: .info)
                    }
                }
            }
        }

        // 3. 흔한 후보 path 직접 시도
        let candidates = [
            "/Tempo", "/BPM", "/Settings", "/Settings/Tempo",
            "/Master", "/Master/Tempo", "/Global", "/Global/Tempo",
            "/devices/0/Tempo", "/devices/0/Sync", "/devices/0/Clock",
            "/devices/0/MasterTempo", "/devices/0/Settings"
        ]
        for path in candidates {
            client.get(path) { result in
                switch result {
                case .success(let json):
                    if let data = json["data"] as? [String: Any] {
                        let kids = (data["children"] as? [String: Any])?.keys.sorted() ?? []
                        let propKeys = (data["properties"] as? [String: Any])?.keys.sorted() ?? []
                        if !kids.isEmpty || !propKeys.isEmpty {
                            SSCLogger.log("UAD ✓ \(path): children=\(kids) properties=\(propKeys)", category: .success)
                        } else {
                            SSCLogger.log("UAD \(path): 응답 있으나 비어있음", category: .debug, level: .debug)
                        }
                    }
                case .failure:
                    break
                }
            }
        }
    }

    /// device 0의 모든 output 열거 + 각 output의 Name/Type/Mute 속성 출력 → monitor output 식별용
    @objc func uadProbeOutputs() {
        let client = UADConsoleClient.shared
        client.get("/devices/0/outputs") { result in
            guard case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let kids = (data["children"] as? [String: Any])?.keys else {
                SSCLogger.log("UAD outputs 응답 비정상", category: .warning); return
            }
            let outputIds = kids.compactMap { Int($0) }.sorted()
            SSCLogger.log("UAD device 0 outputs (\(outputIds.count)개): \(outputIds)", category: .info)
            for outputId in outputIds {
                client.get("/devices/0/outputs/\(outputId)") { sub in
                    guard case .success(let sjson) = sub,
                          let sd = sjson["data"] as? [String: Any],
                          let props = sd["properties"] as? [String: Any] else { return }
                    let name = (props["Name"] as? [String: Any])?["value"] ?? "?"
                    let type = (props["Type"] as? [String: Any])?["value"] ?? "?"
                    let muteDict = props["Mute"] as? [String: Any]
                    let mute = muteDict?["value"] ?? "n/a"
                    let isMonitor = (props["IsMonitor"] as? [String: Any])?["value"] ?? "n/a"
                    SSCLogger.log("UAD output \(outputId): Name=\(name) Type=\(type) Mute=\(mute) IsMonitor=\(isMonitor) keys=\(props.keys.sorted())", category: .info)
                }
            }
        }
    }

    /// 현재 AUX 1 (input 0, send 0) Bypass 값 읽고 반대로 set → UI에서 버튼 토글 확인용
    @objc func uadToggleAux1Bypass() {
        let client = UADConsoleClient.shared
        let basePath = "/devices/0/inputs/0/sends/0"
        client.get(basePath) { result in
            guard case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let props = data["properties"] as? [String: Any],
                  let bypassDict = props["Bypass"] as? [String: Any],
                  let current = bypassDict["value"] as? Int else {
                SSCLogger.log("UAD AUX 1 현재 Bypass 못 읽음", category: .warning); return
            }
            let new = current == 0 ? 1 : 0
            SSCLogger.log("UAD AUX 1 Bypass 토글: \(current) → \(new)", category: .info)
            client.set("\(basePath)/Bypass/value", value: "\(new)")
        }
    }

    /// device 0의 input 0 의 모든 send에 대해 Name + Bypass + Gain 출력 — 6개 send 정체 식별
    @objc func uadProbeAllSendNames() {
        let client = UADConsoleClient.shared
        for sendId in 0..<6 {
            let path = "/devices/0/inputs/0/sends/\(sendId)"
            client.get(path) { result in
                guard case .success(let json) = result,
                      let data = json["data"] as? [String: Any],
                      let props = data["properties"] as? [String: Any] else {
                    SSCLogger.log("UAD send \(sendId) 응답 비정상", category: .warning); return
                }
                let name = (props["Name"] as? [String: Any])?["value"] ?? "?"
                let bypass = (props["Bypass"] as? [String: Any])?["value"] ?? "?"
                let gain = (props["GainTapered"] as? [String: Any])?["value"] ?? "?"
                let type = (props["Type"] as? [String: Any])?["value"] ?? "?"
                SSCLogger.log("UAD send \(sendId): Name=\(name) Type=\(type) Bypass=\(bypass) GainTapered=\(gain)", category: .info)
            }
        }
    }

    /// device 0의 첫 input과 그 첫 send까지 한 번에 조회 — properties 보고 mute path 식별용
    @objc func uadProbeSendStructure() {
        let client = UADConsoleClient.shared

        client.get("/devices/0/inputs") { result in
            guard case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let kids = (data["children"] as? [String: Any])?.keys.sorted(), !kids.isEmpty else {
                SSCLogger.log("UAD inputs 응답 비정상", category: .warning); return
            }
            SSCLogger.log("UAD /devices/0/inputs children: \(kids)", category: .info)
            let firstInput = kids[0]

            // input 자체의 properties
            client.get("/devices/0/inputs/\(firstInput)") { ir in
                if case .success(let ij) = ir,
                   let id = ij["data"] as? [String: Any],
                   let props = id["properties"] as? [String: Any] {
                    SSCLogger.log("UAD input \(firstInput) properties: \(props.keys.sorted())", category: .info)
                }
            }

            // sends children
            client.get("/devices/0/inputs/\(firstInput)/sends") { sr in
                guard case .success(let sj) = sr,
                      let sd = sj["data"] as? [String: Any],
                      let sendKids = (sd["children"] as? [String: Any])?.keys.sorted(), !sendKids.isEmpty else {
                    SSCLogger.log("UAD sends 응답 비정상", category: .warning); return
                }
                SSCLogger.log("UAD /devices/0/inputs/\(firstInput)/sends children: \(sendKids)", category: .info)
                let firstSend = sendKids[0]

                // 첫 send의 properties — Mute 관련 키 식별
                client.get("/devices/0/inputs/\(firstInput)/sends/\(firstSend)") { sx in
                    guard case .success(let sxj) = sx,
                          let sxd = sxj["data"] as? [String: Any],
                          let sxp = sxd["properties"] as? [String: Any] else {
                        SSCLogger.log("UAD send \(firstSend) 응답 비정상", category: .warning); return
                    }
                    SSCLogger.log("UAD send \(firstSend) properties: \(sxp.keys.sorted())", category: .info)
                    for (k, v) in sxp where k.lowercased().contains("mute") {
                        SSCLogger.log("    [MUTE 후보] \(k) = \(v)", category: .success)
                    }
                }
            }
        }
    }

    @objc func uadGetDevices() {
        let client = UADConsoleClient.shared
        client.get("/devices") { result in
            guard case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let children = data["children"] as? [String: Any] else {
                SSCLogger.log("UAD /devices 응답 비정상: \(result)", category: .warning)
                return
            }
            let childKeys = children.keys.sorted()
            SSCLogger.log("UAD 디바이스 \(childKeys.count)개 발견: \(childKeys.joined(separator: ", "))", category: .info)
            // 각 디바이스 한 단계 더 들어가서 properties 보기
            for key in childKeys {
                let path = "/devices/\(key)"
                client.get(path) { sub in
                    guard case .success(let sjson) = sub,
                          let sdata = sjson["data"] as? [String: Any] else {
                        SSCLogger.log("UAD \(path) 비정상", category: .warning)
                        return
                    }
                    let props = sdata["properties"] as? [String: Any] ?? [:]
                    let kids = (sdata["children"] as? [String: Any])?.keys.sorted() ?? []
                    SSCLogger.log("UAD \(path) properties=\(props.keys.sorted()) children=\(kids)", category: .info)
                    // properties에서 식별 정보(이름/모델) 가능한 것 dump
                    for (k, v) in props {
                        if let dict = v as? [String: Any], let value = dict["value"] {
                            SSCLogger.log("    \(k) = \(value)", category: .info)
                        }
                    }
                }
            }
        }
    }

    @objc func openDeviceManager() {
        let manager = DeviceManagerWindowController.shared()
        manager.window?.makeKeyAndOrderFront(nil) // 창이 확실히 앞으로 오도록 강제
        manager.showWindow(nil)
        manager.loadDevices()
    }
    
    @objc func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }
    
    func showPopover() {
        if let button = statusItem.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: NSRectEdge.minY)
        }
    }
    
    func closePopover() {
        popover.performClose(nil)
    }
}
