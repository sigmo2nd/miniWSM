//
//  UADTempoBridge.swift
//  miniWSM
//
//  Cubase(또는 다른 MIDI Clock 송신원)에서 MIDI Clock(0xF8)을 받아 BPM 산출 →
//  UAD Console의 /Tempo/value 로 set.
//
//  설정 흐름:
//  - Cubase: Transport → Project Synchronization Setup → MIDI Clock Destinations에서
//    IAC Driver Bus 활성화. MIDI Clock 항상 송신 또는 재생 시 송신 옵션 켜기.
//  - macOS: Audio MIDI Setup → MIDI Studio → IAC Driver 활성화.
//  - miniWSM: 본 서비스가 모든 MIDI 입력 소스를 listen → Clock pulse 평균 → BPM
//
//  주의: MIDI Clock은 24 PPQ. Cubase가 정지하면 Clock 송신 멈춤 → BPM 동기화도 멈춤
//        (UAD는 마지막 값 유지).
//

import Foundation
import CoreMIDI
import CoreAudio

class UADTempoBridge: ObservableObject {
    static let shared = UADTempoBridge()

    // MARK: - 설정 (UserDefaults)

    private let enabledKey = "tempoBridgeEnabled"
    private let sourceKey = "tempoBridgeSourceName"

    var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            newValue ? start() : stop()
        }
    }

    /// 선택된 MIDI 소스 이름. nil = 전체 소스 연결 (이전 동작)
    var selectedSourceName: String? {
        get { UserDefaults.standard.string(forKey: sourceKey) }
        set {
            if let v = newValue { UserDefaults.standard.set(v, forKey: sourceKey) }
            else { UserDefaults.standard.removeObject(forKey: sourceKey) }
            // 활성 상태면 재연결
            if isEnabled {
                stop()
                start()
            }
        }
    }

    /// 현재 시스템에 노출된 모든 MIDI 입력 소스 이름 목록
    static func availableSourceNames() -> [String] {
        let n = MIDIGetNumberOfSources()
        var names: [String] = []
        for i in 0..<n {
            let src = MIDIGetSource(i)
            guard src != 0 else { continue }
            var name: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(src, kMIDIPropertyDisplayName, &name)
            if let n = name?.takeRetainedValue() as String? { names.append(n) }
        }
        return names
    }

    // MARK: - 외부 관찰

    /// 마지막으로 산출된 BPM (UI 표시용)
    @Published private(set) var currentBPM: Double = 0
    @Published private(set) var isReceivingClock: Bool = false

    // MARK: - 내부 상태

    private var client = MIDIClientRef()
    private var inputPort = MIDIPortRef()
    private var connectedSources: [MIDIEndpointRef] = []

    /// 마지막 clock pulse의 mach absolute time (호스트 타임)
    private var lastClockTime: UInt64 = 0
    /// 최근 N개 pulse 간격(초) — 평활화용. 96 = 1 whole note (4/4 한 마디 분량).
    private var intervalBuffer: [Double] = []
    private let bufferSize = 96

    /// 송신 throttle
    private var lastSentBPM: Double = 0
    private var lastSentAt: TimeInterval = 0
    private let minSendInterval: TimeInterval = 0.5    // 최대 2Hz 송신
    private let minBPMChange: Double = 0.5             // jitter 무시용 — 0.5 BPM 미만 변화는 송신 안 함

    /// "수신 중" 표시 timeout — 마지막 clock 후 N초 지나면 false
    private var receivingTimeoutWork: DispatchWorkItem?

    private init() {}

    // MARK: - 라이프사이클

    func start() {
        guard client == 0 else { return }
        let status = MIDIClientCreate("miniWSM Tempo Bridge" as CFString, nil, nil, &client)
        guard status == noErr else {
            SSCLogger.log("MIDI Client 생성 실패 (status=\(status))", category: .error)
            return
        }

        let receiveBlock: MIDIReceiveBlock = { [weak self] eventListPtr, _ in
            self?.handleEventList(eventListPtr)
        }
        let portStatus = MIDIInputPortCreateWithProtocol(
            client, "Input" as CFString, ._1_0, &inputPort, receiveBlock
        )
        guard portStatus == noErr else {
            SSCLogger.log("MIDI Input Port 생성 실패 (status=\(portStatus))", category: .error)
            return
        }

        connectSources()
        SSCLogger.log("UAD Tempo Bridge 시작 — \(connectedSources.count)개 MIDI 소스 연결", category: .success)
    }

    func stop() {
        for src in connectedSources {
            MIDIPortDisconnectSource(inputPort, src)
        }
        connectedSources.removeAll()
        if inputPort != 0 {
            MIDIPortDispose(inputPort)
            inputPort = 0
        }
        if client != 0 {
            MIDIClientDispose(client)
            client = 0
        }
        DispatchQueue.main.async {
            self.isReceivingClock = false
            self.currentBPM = 0
        }
        SSCLogger.log("UAD Tempo Bridge 중지", category: .info)
    }

    /// selectedSourceName이 설정돼 있으면 그 소스만, nil이면 전체 소스 연결.
    /// 여러 소스가 동시에 클럭(24 PPQ)을 보내면 펄스가 intervalBuffer에 뒤섞여 BPM이
    /// 배수로 튀므로, 가능하면 단일 소스만 연결하는 게 정확하다.
    private func connectSources() {
        let wanted = selectedSourceName
        let n = MIDIGetNumberOfSources()
        for i in 0..<n {
            let src = MIDIGetSource(i)
            guard src != 0 else { continue }
            var name: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(src, kMIDIPropertyDisplayName, &name)
            let nameStr = name?.takeRetainedValue() as String? ?? "?"
            // 특정 소스를 선택한 경우 이름이 일치하는 것만 연결
            if let wanted = wanted, nameStr != wanted { continue }
            let r = MIDIPortConnectSource(inputPort, src, nil)
            if r == noErr {
                connectedSources.append(src)
                SSCLogger.log("MIDI source 연결: \(nameStr)", category: .info, level: .debug)
            }
        }
        if let wanted = wanted, connectedSources.isEmpty {
            SSCLogger.log("선택한 MIDI 소스 '\(wanted)'를 찾지 못함 — 클럭 수신 불가", category: .error)
        }
    }

    // MARK: - MIDI 수신

    private func handleEventList(_ ptr: UnsafePointer<MIDIEventList>) {
        let numPackets = Int(ptr.pointee.numPackets)
        guard numPackets > 0 else { return }

        // 원본 list 메모리 안의 첫 packet 주소를 그대로 가리킴.
        // (값 복사 후 &packet 하면 스택 주소가 되어 MIDIEventPacketNext가 garbage를 반환 → crash)
        let listMutable = UnsafeMutablePointer(mutating: ptr)
        var packetPtr: UnsafeMutablePointer<MIDIEventPacket> =
            withUnsafeMutablePointer(to: &listMutable.pointee.packet) { $0 }

        for _ in 0..<numPackets {
            let timestamp = packetPtr.pointee.timeStamp
            let count = Int(packetPtr.pointee.wordCount)

            withUnsafeBytes(of: &packetPtr.pointee.words) { bytes in
                let words = bytes.bindMemory(to: UInt32.self)
                for i in 0..<min(count, words.count) {
                    let word = words[i]
                    let mt = (word >> 28) & 0xF
                    // mt == 0x1: System Real Time / System Common (UMP MIDI 1.0)
                    if mt == 0x1 {
                        let status = UInt8((word >> 16) & 0xFF)
                        if status == 0xF8 {  // Timing Clock
                            handleClockPulse(timestamp: timestamp)
                        }
                    }
                }
            }

            packetPtr = MIDIEventPacketNext(packetPtr)
        }
    }

    private func handleClockPulse(timestamp: UInt64) {
        if lastClockTime == 0 {
            lastClockTime = timestamp
            return
        }
        let deltaHost = timestamp &- lastClockTime
        lastClockTime = timestamp

        let intervalSec = hostTimeToSeconds(deltaHost)
        // 비정상 값 필터 (40ms 이상 = <62 BPM, 5ms 미만 = >500 BPM)
        guard intervalSec > 0.005 && intervalSec < 0.04 else { return }

        intervalBuffer.append(intervalSec)
        if intervalBuffer.count > bufferSize {
            intervalBuffer.removeFirst()
        }
        guard intervalBuffer.count >= 4 else { return }

        let avg = intervalBuffer.reduce(0, +) / Double(intervalBuffer.count)
        let rawBPM = 2.5 / avg   // 60 / (interval * 24)
        let bpm = Self.snap(rawBPM)

        DispatchQueue.main.async {
            self.currentBPM = bpm
            if !self.isReceivingClock {
                self.isReceivingClock = true
            }
            self.scheduleReceivingTimeout()
        }

        // 송신 throttle
        let now = CFAbsoluteTimeGetCurrent()
        if abs(bpm - lastSentBPM) >= minBPMChange && (now - lastSentAt) >= minSendInterval {
            UADConsoleClient.shared.set("/Tempo/value", value: String(format: "%.2f", bpm))
            lastSentBPM = bpm
            lastSentAt = now
        }
    }

    /// 정수에 매우 가까우면 정수로 스냅, 아니면 0.5 단위로 반올림 — DAW 일반적 BPM 값에 맞춤
    private static func snap(_ bpm: Double) -> Double {
        let toInt = bpm.rounded()
        if abs(bpm - toInt) < 0.15 {
            return toInt
        }
        // 0.5 단위로 반올림 (예: 164.5, 165, 165.5)
        return (bpm * 2).rounded() / 2
    }

    private func scheduleReceivingTimeout() {
        receivingTimeoutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.isReceivingClock = false
        }
        receivingTimeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    // MARK: - 헬퍼

    private static var hostTimeBaseSet = false
    private static var hostTimeBase = mach_timebase_info_data_t()

    private func hostTimeToSeconds(_ host: UInt64) -> Double {
        if !Self.hostTimeBaseSet {
            mach_timebase_info(&Self.hostTimeBase)
            Self.hostTimeBaseSet = true
        }
        let nanos = Double(host) * Double(Self.hostTimeBase.numer) / Double(Self.hostTimeBase.denom)
        return nanos / 1_000_000_000.0
    }
}
