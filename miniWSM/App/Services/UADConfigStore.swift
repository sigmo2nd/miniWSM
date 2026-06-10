//
//  UADConfigStore.swift
//  miniWSM
//
//  사용자 채널 설정 영구 저장 (UserDefaults).
//  - monitored: 메뉴에 표시할 채널들
//  - autoMute: 그 중 "피드백방지" 발화 시 mute할 채널들
//  - autoEngageOnMonitorUnmute: 모니터(스피커) unmute → ON 감지 시 자동으로 피드백방지 켜기
//

import Foundation
import Combine

struct UADChannelConfig: Codable, Hashable, Identifiable {
    var id: String           // 안정 키 — 보통 "dev{N}-in{X}" 또는 "dev{N}-in{X}-{Y}" (linked)
    var deviceId: Int
    var inputIds: [Int]      // stereo-linked면 2개
    var label: String        // UI 표시 이름 (input의 Name 또는 사용자 별칭)
    var isMonitored: Bool    // 메뉴에 표시
    var isAutoMute: Bool     // 피드백방지/자동 mute 대상
}

class UADConfigStore: ObservableObject {
    static let shared = UADConfigStore()

    @Published var channels: [UADChannelConfig] = []
    @Published var autoEngageOnMonitorUnmute: Bool = false

    /// channel.id → sendId(string) → wasMuted (true=Bypass 1=muted, false=active)
    /// 사용자가 수동으로 저장한 send 상태 스냅샷. 앱 재시작 후에도 유지.
    @Published var sendSnapshots: [String: [String: Bool]] = [:]

    private let channelsKey = "uadChannels.v1"
    private let triggerKey = "uadAutoEngageOnMonitorUnmute"
    private let snapshotsKey = "uadSendSnapshots.v1"

    private init() {
        load()
    }

    var monitoredChannels: [UADChannelConfig] { channels.filter { $0.isMonitored } }
    var autoMuteChannels: [UADChannelConfig] { channels.filter { $0.isMonitored && $0.isAutoMute } }

    func save() {
        if let data = try? JSONEncoder().encode(channels) {
            UserDefaults.standard.set(data, forKey: channelsKey)
        }
        UserDefaults.standard.set(autoEngageOnMonitorUnmute, forKey: triggerKey)
        if let data = try? JSONEncoder().encode(sendSnapshots) {
            UserDefaults.standard.set(data, forKey: snapshotsKey)
        }
        objectWillChange.send()
    }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: channelsKey),
           let decoded = try? JSONDecoder().decode([UADChannelConfig].self, from: data) {
            channels = decoded
        }
        autoEngageOnMonitorUnmute = UserDefaults.standard.bool(forKey: triggerKey)
        if let data = UserDefaults.standard.data(forKey: snapshotsKey),
           let decoded = try? JSONDecoder().decode([String: [String: Bool]].self, from: data) {
            sendSnapshots = decoded
        }
    }

    /// 디스커버리 결과를 받아 채널 목록을 생성/업데이트.
    /// - 기존 설정 (isMonitored, isAutoMute) 은 id 기준으로 보존
    func mergeDiscovered(_ discovered: [UADChannelConfig]) {
        var existingMap = Dictionary(uniqueKeysWithValues: channels.map { ($0.id, $0) })
        var merged: [UADChannelConfig] = []
        for d in discovered {
            if let existing = existingMap.removeValue(forKey: d.id) {
                // 라벨은 디스커버리 최신값으로 갱신, 사용자 선택은 보존
                var updated = d
                updated.isMonitored = existing.isMonitored
                updated.isAutoMute = existing.isAutoMute
                merged.append(updated)
            } else {
                merged.append(d)
            }
        }
        channels = merged
        save()
    }

    func toggleMonitored(_ id: String) {
        if let idx = channels.firstIndex(where: { $0.id == id }) {
            channels[idx].isMonitored.toggle()
            // 모니터링 끄면 autoMute도 같이 꺼짐
            if !channels[idx].isMonitored {
                channels[idx].isAutoMute = false
            }
            save()
        }
    }

    func toggleAutoMute(_ id: String) {
        if let idx = channels.firstIndex(where: { $0.id == id }) {
            // 모니터링 안 된 채널은 autoMute 불가
            guard channels[idx].isMonitored else { return }
            channels[idx].isAutoMute.toggle()
            save()
        }
    }
}
