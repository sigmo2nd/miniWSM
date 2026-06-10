//
//  UADChannelMuter.swift
//  miniWSM
//
//  UAD Console 채널의 "true mute" — input의 모든 send를 Bypass=0으로 일괄 설정.
//  Apollo Console 기본 mute는 output만 끄고 cue/aux send는 살아있어서, 마이크가 PA/모니터로
//  계속 새는 문제가 있음. 이걸 우회.
//
//  핵심 사실 (라이브 캡처로 확인됨):
//  - send에는 Mute 속성 없음. Bypass(int 0/1)가 mute 역할.
//  - Bypass=1 = 진짜 bypass됨 = MUTED. Bypass=0 = 활성(signal flows).
//  - 스테레오 링크 채널(예: 3-4)은 input 2, 3 양쪽 다 set 해야 함.
//

import Foundation
import Combine

class UADChannelMuter: ObservableObject {
    static let shared = UADChannelMuter()

    enum SendKind {
        case aux, cue, unknown
    }

    /// 한 send의 라이브 상태
    struct Send: Hashable {
        let id: Int
        let name: String
        let kind: SendKind
        var isMuted: Bool   // true = Bypass=1 = muted. false = Bypass=0 = active(signal flows)
    }

    /// 한 "버튼"에 대응되는 논리 채널. inputIds가 여러 개면 stereo-linked pair.
    struct Channel: Hashable {
        let id: String          // 안정적 키 (UserDefaults / dict 용)
        let label: String       // UI 표시
        let deviceId: Int
        let inputIds: [Int]
        let isHandheld: Bool    // Auto 모드에서 비-핸드헬드만 자동 mute
    }

    // MARK: - 채널 (UADConfigStore에서 동적으로 가져옴)

    /// UADConfigStore의 isMonitored 채널들 (메뉴 표시 + true mute 대상)
    static var allChannels: [Channel] {
        UADConfigStore.shared.monitoredChannels.map(channelFromConfig)
    }

    /// 자동 mute (피드백방지) 대상 — autoMute 표시된 모니터링 채널만
    static var nonHandhelds: [Channel] {
        UADConfigStore.shared.autoMuteChannels.map(channelFromConfig)
    }

    private static func channelFromConfig(_ c: UADChannelConfig) -> Channel {
        Channel(id: c.id, label: c.label, deviceId: c.deviceId, inputIds: c.inputIds, isHandheld: !c.isAutoMute)
    }

    /// 디바이스 라벨 — 디스커버리에서 가져온 이름 우선, fallback은 device id
    static func interfaceLabel(deviceId: Int) -> String {
        if let name = UADInputDiscovery.shared.deviceNames[deviceId] {
            return name
        }
        return "Interface \(deviceId == 0 ? "A" : (deviceId == 1 ? "B" : "\(deviceId)"))"
    }

    // MARK: - 외부 관찰

    /// channel.id → 그 채널 첫 inputId의 send 목록 (UI 표시용; 페어 채널은 첫 input 기준)
    @Published private(set) var sendsByChannel: [String: [Send]] = [:]

    /// channel.id → 현재 "true muted" 여부 (사용자가 본 앱에서 토글한 상태)
    @Published private(set) var trueMuted: [String: Bool] = [:]

    // MARK: - 내부 상태

    // (이전 in-memory snapshot은 영구 스냅샷(UADConfigStore.sendSnapshots)으로 대체됨)

    /// deviceId → 현재 활성화된 CUE 버스 개수 (Console에서 설정 가능, 보통 2~4)
    @Published private(set) var cueBusCountByDevice: [Int: Int] = [:]

    /// 하나의 send를 식별하는 path 키 → (channelId, sendId, inputId)
    private struct PathKey: Hashable {
        let deviceId: Int
        let inputId: Int
        let sendId: Int
        var path: String { "/devices/\(deviceId)/inputs/\(inputId)/sends/\(sendId)/Bypass/value" }
    }

    private var pathToCoord: [String: (channelId: String, inputId: Int, sendId: Int)] = [:]

    private init() {}

    // MARK: - 라이프사이클

    /// 모든 채널의 send 디스커버리 + 초기 상태 + Bypass subscribe.
    /// AppDelegate에서 connect 후 한 번만 호출.
    /// 사용자가 모니터링 표시한 채널 모두에 대해 send 디스커버리 + subscribe.
    /// 호출 가능 — 설정 변경 시 다시 부르면 새 채널 인식됨.
    func startMonitoring() {
        SSCLogger.log("UAD 채널 모니터링 (start/refresh): \(Self.allChannels.count)개 채널", category: .info)

        let deviceIds = Set(Self.allChannels.map { $0.deviceId })
        for did in deviceIds where cueBusCountByDevice[did] == nil {
            fetchCueBusCount(deviceId: did)
        }
        for channel in Self.allChannels where sendsByChannel[channel.id] == nil {
            discoverChannelSends(channel)
        }
    }

    private func fetchCueBusCount(deviceId: Int) {
        UADConsoleClient.shared.get("/devices/\(deviceId)") { [weak self] result in
            guard let self = self,
                  case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let props = data["properties"] as? [String: Any],
                  let dict = props["CueBusCount"] as? [String: Any] else { return }
            let count: Int = (dict["value"] as? Int)
                          ?? (dict["value"] as? NSNumber)?.intValue
                          ?? 4
            DispatchQueue.main.async {
                self.cueBusCountByDevice[deviceId] = count
            }
            SSCLogger.log("UAD device \(deviceId) CueBusCount = \(count)", category: .info)
        }
    }

    // MARK: - 디스커버리

    private func discoverChannelSends(_ channel: Channel) {
        // 첫 inputId 기준으로 send 목록 조회 (페어인 경우도 동일 구조)
        guard let primaryInput = channel.inputIds.first else { return }
        let sendsListPath = "/devices/\(channel.deviceId)/inputs/\(primaryInput)/sends"

        UADConsoleClient.shared.get(sendsListPath) { [weak self] result in
            guard let self = self,
                  case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let kids = (data["children"] as? [String: Any])?.keys else {
                SSCLogger.log("UAD send 디스커버리 실패: \(channel.label)", category: .warning)
                return
            }
            let sendIds = kids.compactMap { Int($0) }.sorted()
            // 각 send의 Name + Bypass 조회
            for sendId in sendIds {
                self.fetchSendInfo(channel: channel, primaryInput: primaryInput, sendId: sendId)
            }
        }
    }

    private func fetchSendInfo(channel: Channel, primaryInput: Int, sendId: Int) {
        let path = "/devices/\(channel.deviceId)/inputs/\(primaryInput)/sends/\(sendId)"
        UADConsoleClient.shared.get(path) { [weak self] result in
            guard let self = self,
                  case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let props = data["properties"] as? [String: Any] else { return }
            let name = ((props["Name"] as? [String: Any])?["value"] as? String) ?? "?"
            let bypassVal: Int = {
                guard let dict = props["Bypass"] as? [String: Any] else { return 0 }
                if let i = dict["value"] as? Int { return i }
                if let b = dict["value"] as? Bool { return b ? 1 : 0 }
                if let n = dict["value"] as? NSNumber { return n.intValue }
                return 0
            }()
            let kind: SendKind = {
                let upper = name.uppercased()
                if upper.contains("AUX") { return .aux }
                if upper.contains("CUE") { return .cue }
                if upper.contains("HP")  { return .cue }
                return .unknown
            }()
            let send = Send(id: sendId, name: name, kind: kind, isMuted: bypassVal != 0)

            DispatchQueue.main.async {
                var list = self.sendsByChannel[channel.id] ?? []
                if let idx = list.firstIndex(where: { $0.id == sendId }) {
                    list[idx] = send
                } else {
                    list.append(send)
                    list.sort { $0.id < $1.id }
                }
                self.sendsByChannel[channel.id] = list
            }

            // 페어 채널의 모든 inputId에 대해 Bypass subscribe (라이브 동기화)
            for inputId in channel.inputIds {
                self.subscribeBypass(channel: channel, inputId: inputId, sendId: sendId)
            }
        }
    }

    private func subscribeBypass(channel: Channel, inputId: Int, sendId: Int) {
        let path = "/devices/\(channel.deviceId)/inputs/\(inputId)/sends/\(sendId)/Bypass/value"
        pathToCoord[path] = (channel.id, inputId, sendId)
        UADConsoleClient.shared.subscribe(path) { [weak self] json in
            guard let self = self else { return }

            // 응답 구조 진단용 로그 (한 번이라도 봤으면 제거 가능)
            if inputId == channel.inputIds.first, sendId == 0 {
                SSCLogger.log("UAD subscribe push (\(channel.label)/send0): data=\(json["data"] ?? "nil")", category: .debug, level: .info)
            }

            // 가능한 응답 형식 모두 시도:
            // 1) {"data": 1}                    → Int 직접
            // 2) {"data": {"value": 1}}          → dict 안 value
            // 3) {"data": {"value": 1, ...}}    → dict 다른 키 포함
            // 4) {"data": true}                 → Bool
            let parsedValue: Int? = {
                if let i = json["data"] as? Int { return i }
                if let b = json["data"] as? Bool { return b ? 1 : 0 }
                if let dict = json["data"] as? [String: Any] {
                    if let i = dict["value"] as? Int { return i }
                    if let b = dict["value"] as? Bool { return b ? 1 : 0 }
                    if let n = dict["value"] as? NSNumber { return n.intValue }
                }
                if let n = json["data"] as? NSNumber { return n.intValue }
                return nil
            }()

            guard let value = parsedValue else {
                SSCLogger.log("UAD subscribe 응답 파싱 실패 (\(channel.label)/send\(sendId)): \(json)", category: .warning)
                return
            }

            if inputId == channel.inputIds.first {
                DispatchQueue.main.async {
                    if var list = self.sendsByChannel[channel.id],
                       let idx = list.firstIndex(where: { $0.id == sendId }) {
                        list[idx].isMuted = (value != 0)
                        self.sendsByChannel[channel.id] = list
                    }
                }
            }
        }
    }

    // MARK: - 공개 API

    func sends(for channel: Channel) -> [Send] {
        sendsByChannel[channel.id] ?? []
    }

    func auxSends(for channel: Channel) -> [Send] {
        sends(for: channel).filter { $0.kind == .aux }
    }

    /// 디바이스에 설정된 CueBusCount 만큼만 반환 (없으면 전체)
    func cueSends(for channel: Channel) -> [Send] {
        let allCues = sends(for: channel).filter { $0.kind == .cue }
        guard let limit = cueBusCountByDevice[channel.deviceId] else { return allCues }
        return Array(allCues.prefix(limit))
    }

    func isTrueMuted(_ channel: Channel) -> Bool {
        trueMuted[channel.id] ?? false
    }

    func toggleTrueMute(_ channel: Channel) {
        if isTrueMuted(channel) {
            unmute(channel)
        } else {
            mute(channel)
        }
    }

    /// 채널의 모든 send를 Bypass=1(mute)으로 set. 스냅샷은 별도(captureSnapshot)로 관리.
    func mute(_ channel: Channel) {
        let current = sends(for: channel)
        SSCLogger.log("UAD mute 시작: \(channel.label) (sends=\(current.count), inputIds=\(channel.inputIds))", category: .info)
        guard !current.isEmpty else {
            SSCLogger.log("UAD mute 중단: \(channel.label) 의 send 목록이 비어있음 (디스커버리 미완료?)", category: .warning)
            return
        }
        for inputId in channel.inputIds {
            for s in current {
                let path = "/devices/\(channel.deviceId)/inputs/\(inputId)/sends/\(s.id)/Bypass/value"
                UADConsoleClient.shared.set(path, value: "1")
            }
        }
        DispatchQueue.main.async { self.trueMuted[channel.id] = true }
        SSCLogger.log("UAD true mute 완료: \(channel.label) → \(channel.inputIds.count * current.count)개 set 송신", category: .success)
    }

    /// 모든 send를 active(Bypass=0)로 풀기. 스냅샷 무시 — 영구 muted로 박힌 send를 깨우기 위함.
    func unmute(_ channel: Channel) {
        let current = sends(for: channel)
        SSCLogger.log("UAD unmute 시작: \(channel.label)", category: .info)
        guard !current.isEmpty else {
            SSCLogger.log("UAD unmute 중단: \(channel.label) 의 send 목록이 비어있음", category: .warning)
            return
        }
        for inputId in channel.inputIds {
            for s in current {
                let path = "/devices/\(channel.deviceId)/inputs/\(inputId)/sends/\(s.id)/Bypass/value"
                UADConsoleClient.shared.set(path, value: "0")
            }
        }
        DispatchQueue.main.async { self.trueMuted[channel.id] = false }
        SSCLogger.log("UAD true mute 해제 완료: \(channel.label) → 모든 send active", category: .success)
    }

    /// 모니터링 표시한 모든 채널의 현재 send Bypass 상태를 영구 스냅샷으로 저장.
    /// 사용자가 send 셋업 마친 시점에 한 번 호출. true mute 발화 중일 땐 사용 금지(현재 muted 상태가 저장됨).
    func captureSnapshotForAllMonitored() {
        var snapshots: [String: [String: Bool]] = UADConfigStore.shared.sendSnapshots
        var saved = 0
        for ch in Self.allChannels {
            // 발화 중인 채널은 제외 — 현재 muted 상태가 저장되어버림
            guard !isTrueMuted(ch) else {
                SSCLogger.log("UAD 스냅샷 건너뜀: \(ch.label) (현재 true mute 발화 중)", category: .warning)
                continue
            }
            let current = sends(for: ch)
            guard !current.isEmpty else { continue }
            var snap: [String: Bool] = [:]
            for s in current {
                snap[String(s.id)] = s.isMuted
            }
            snapshots[ch.id] = snap
            saved += 1
        }
        UADConfigStore.shared.sendSnapshots = snapshots
        UADConfigStore.shared.save()
        SSCLogger.log("UAD send 스냅샷 저장: \(saved)개 채널", category: .success)
    }

    /// 비-핸드헬드 전부 토글 (현재 하나라도 unmuted면 전부 mute, 모두 muted면 전부 unmute)
    func toggleAllNonHandhelds() {
        let anyUnmuted = Self.nonHandhelds.contains { !isTrueMuted($0) }
        for ch in Self.nonHandhelds {
            if anyUnmuted {
                if !isTrueMuted(ch) { mute(ch) }
            } else {
                if isTrueMuted(ch) { unmute(ch) }
            }
        }
    }
}
