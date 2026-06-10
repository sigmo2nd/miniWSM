//
//  UADMonitorWatcher.swift
//  miniWSM
//
//  UAD Console의 모니터(Control Room) output mute 상태를 subscribe로 추적.
//  mute 변화 감지 시:
//    - unmute (speaker ON) → 피드백방지 자동 ON: nonHandhelds 채널 전부 mute
//    - mute   (speaker OFF) → 피드백방지 자동 OFF: nonHandhelds 채널 전부 복원
//
//  활성화 조건: UADConfigStore.autoEngageOnMonitorUnmute == true
//

import Foundation

class UADMonitorWatcher {
    static let shared = UADMonitorWatcher()

    private(set) var monitorMutePath: String?
    private var lastMuteState: Int?
    private var started = false

    private init() {}

    /// 디스커버리 + subscribe 시작. AppDelegate에서 한 번 호출.
    func start(deviceId: Int = 0) {
        guard !started else { return }
        started = true
        discoverMonitorOutput(deviceId: deviceId)
    }

    private func discoverMonitorOutput(deviceId: Int) {
        UADConsoleClient.shared.get("/devices/\(deviceId)/outputs") { [weak self] result in
            guard case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let kids = (data["children"] as? [String: Any])?.keys else {
                SSCLogger.log("UAD monitor: outputs 조회 실패", category: .warning); return
            }
            let outputIds = kids.compactMap { Int($0) }.sorted()
            for outputId in outputIds {
                self?.checkIfMonitor(deviceId: deviceId, outputId: outputId)
            }
        }
    }

    private func checkIfMonitor(deviceId: Int, outputId: Int) {
        UADConsoleClient.shared.get("/devices/\(deviceId)/outputs/\(outputId)") { [weak self] result in
            guard case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let props = data["properties"] as? [String: Any],
                  let nameDict = props["Name"] as? [String: Any],
                  let name = nameDict["value"] as? String else { return }

            // "MONITOR" 라는 Name을 가진 output을 찾는다 (Mute 속성도 있어야 함)
            guard name.uppercased().contains("MONITOR"), props["Mute"] != nil else { return }
            // 이미 찾았으면 스킵
            guard self?.monitorMutePath == nil else { return }

            let path = "/devices/\(deviceId)/outputs/\(outputId)/Mute/value"
            self?.monitorMutePath = path
            SSCLogger.log("UAD monitor 식별: \(name) (output \(outputId)) → \(path)", category: .success)
            self?.subscribeToMonitorMute(path: path)
        }
    }

    private func subscribeToMonitorMute(path: String) {
        UADConsoleClient.shared.subscribe(path) { [weak self] json in
            guard let value = Self.parseIntValue(json) else { return }
            self?.handleMuteChange(newValue: value)
        }
    }

    private func handleMuteChange(newValue: Int) {
        let prev = lastMuteState
        lastMuteState = newValue

        // 첫 push는 초기 상태 캐싱용 (변화 아님)
        guard let prev = prev else {
            SSCLogger.log("UAD monitor 초기 상태: \(newValue == 0 ? "unmuted" : "muted")", category: .info, level: .debug)
            return
        }
        guard prev != newValue else { return }

        let isUnmuteEvent = (prev == 1 && newValue == 0)
        let isMuteEvent   = (prev == 0 && newValue == 1)

        SSCLogger.log("UAD monitor 상태 전이: \(prev) → \(newValue)", category: .info)

        guard UADConfigStore.shared.autoEngageOnMonitorUnmute else {
            SSCLogger.log("UAD: 자동 트리거 OFF — 동작 안 함", category: .info, level: .debug)
            return
        }

        let muter = UADChannelMuter.shared
        let targets = UADChannelMuter.nonHandhelds

        if isUnmuteEvent {
            SSCLogger.log("UAD: 모니터 unmute (스피커 ON) → 피드백방지 자동 ON", category: .success)
            for ch in targets where !muter.isTrueMuted(ch) {
                muter.mute(ch)
            }
        } else if isMuteEvent {
            SSCLogger.log("UAD: 모니터 mute (스피커 OFF) → 피드백방지 자동 OFF", category: .success)
            for ch in targets where muter.isTrueMuted(ch) {
                muter.unmute(ch)
            }
        }
    }

    private static func parseIntValue(_ json: [String: Any]) -> Int? {
        if let i = json["data"] as? Int { return i }
        if let b = json["data"] as? Bool { return b ? 1 : 0 }
        if let dict = json["data"] as? [String: Any] {
            if let i = dict["value"] as? Int { return i }
            if let b = dict["value"] as? Bool { return b ? 1 : 0 }
            if let n = dict["value"] as? NSNumber { return n.intValue }
        }
        if let n = json["data"] as? NSNumber { return n.intValue }
        return nil
    }
}
