//
//  UADSettingsView.swift
//  miniWSM
//
//  UAD 채널 설정 — 디바이스별 input 목록을 스크롤로 보고
//  "모니터링" + "자동 뮤트" 체크. 하단에 자동 트리거 옵션.
//

import SwiftUI

struct UADSettingsView: View {
    @ObservedObject var store: UADConfigStore = .shared

    private var deviceIds: [Int] {
        Set(store.channels.map { $0.deviceId }).sorted()
    }

    private func deviceLabel(_ deviceId: Int) -> String {
        UADInputDiscovery.shared.deviceNames[deviceId]
            ?? "Device \(deviceId)"
    }

    private func channels(for deviceId: Int) -> [UADChannelConfig] {
        store.channels
            .filter { $0.deviceId == deviceId }
            .sorted { ($0.inputIds.first ?? 0) < ($1.inputIds.first ?? 0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("UAD 채널 설정").font(.title3).bold()
                Spacer()
                Button(action: rediscover) {
                    Label("새로고침", systemImage: "arrow.clockwise")
                }
                .help("UAD Console에서 input 목록 다시 가져오기")
            }
            .padding()

            Divider()

            if store.channels.isEmpty {
                ContentUnavailableView(label: {
                    Label("발견된 채널 없음", systemImage: "questionmark.circle")
                }, description: {
                    Text("UAD Console이 실행 중인지 확인하고 새로고침을 누르세요.")
                })
                .padding()
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        ForEach(deviceIds, id: \.self) { deviceId in
                            deviceSection(deviceId: deviceId)
                        }
                    }
                    .padding()
                }
            }

            Divider()

            // 자동 트리거 옵션
            VStack(alignment: .leading, spacing: 8) {
                Text("자동 트리거").font(.headline)
                Toggle(isOn: Binding(
                    get: { store.autoEngageOnMonitorUnmute },
                    set: { store.autoEngageOnMonitorUnmute = $0; store.save() }
                )) {
                    VStack(alignment: .leading) {
                        Text("모니터 unmute 시 피드백방지 켜기")
                        Text("스피커가 켜지는 순간 자동 뮤트 채널들을 mute합니다.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding()
        }
        .frame(minWidth: 540, minHeight: 480)
    }

    private func deviceSection(deviceId: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(deviceLabel(deviceId))
                .font(.headline)
                .foregroundColor(.secondary)

            // 헤더
            HStack {
                Text("모니터")
                    .frame(width: 50, alignment: .center)
                Text("자동 mute")
                    .frame(width: 70, alignment: .center)
                Text("채널 이름")
                Spacer()
                Text("Input")
                    .foregroundColor(.secondary)
            }
            .font(.caption)
            .foregroundColor(.secondary)
            .padding(.horizontal, 6)

            VStack(spacing: 0) {
                ForEach(channels(for: deviceId)) { ch in
                    ForEach(inputRows(for: ch)) { row in
                        channelRow(ch, row: row)
                    }
                    Divider()
                }
            }
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(6)
        }
    }

    private enum StereoPosition { case none, top, bottom }

    private struct InputRow: Identifiable {
        let inputId: Int
        let label: String
        let position: StereoPosition
        var id: Int { inputId }
    }

    private func inputRows(for ch: UADChannelConfig) -> [InputRow] {
        if ch.inputIds.count <= 1 {
            return ch.inputIds.map { InputRow(inputId: $0, label: ch.label, position: .none) }
        }
        let parts = ch.label.split(separator: "/").map { String($0).trimmingCharacters(in: .whitespaces) }
        return ch.inputIds.enumerated().map { (i, inputId) in
            InputRow(
                inputId: inputId,
                label: i < parts.count ? parts[i] : "Input \(inputId + 1)",
                position: i == 0 ? .top : .bottom
            )
        }
    }

    private func channelRow(_ ch: UADChannelConfig, row: InputRow) -> some View {
        HStack {
            Toggle("", isOn: Binding(
                get: { ch.isMonitored },
                set: { _ in store.toggleMonitored(ch.id) }
            ))
            .labelsHidden()
            .frame(width: 50, alignment: .center)

            Toggle("", isOn: Binding(
                get: { ch.isAutoMute },
                set: { _ in store.toggleAutoMute(ch.id) }
            ))
            .labelsHidden()
            .disabled(!ch.isMonitored)
            .frame(width: 70, alignment: .center)

            Text(row.label)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            // 스테레오 링크 시각 표시 — 별도 컬럼으로 분리, 항상 폭 점유 (이름 밀림 방지)
            Image(systemName: "link")
                .font(.system(size: 10))
                .foregroundColor(Color.accentColor.opacity(row.position == .none ? 0 : 0.7))
                .frame(width: 14)

            Text(String(row.inputId + 1))
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
                .frame(width: 24, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    private func rediscover() {
        let deviceIdsToScan = (0..<2).map { $0 }   // Apollo 8 + Sub
        UADInputDiscovery.shared.discoverAll(deviceIds: deviceIdsToScan)
    }
}

#Preview {
    UADSettingsView()
        .frame(width: 600, height: 500)
}
