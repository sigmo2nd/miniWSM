//
//  UADInsertsView.swift
//  miniWSM
//
//  채널 인서트 8칸 — Console 화면엔 1~4번만 보임.
//  - 5~8번(엔진 슬롯 4~7): 플러그인 넣기/빼기 가능
//  - 1~4번: Console 관할이라 넣기/빼기는 막고, 전원/프리셋/파라미터만
//  - 파라미터는 펼칠 때 lazy 로드, 많으면 이름 검색
//

import SwiftUI

struct UADInsertsView: View {
    @ObservedObject var store: UADConfigStore = .shared
    @ObservedObject var service: UADInsertService = .shared

    @State private var selectedChannelId: String?

    private var sortedChannels: [UADChannelConfig] {
        store.channels.sorted {
            ($0.deviceId, $0.inputIds.first ?? 0) < ($1.deviceId, $1.inputIds.first ?? 0)
        }
    }

    private func channelLabel(_ ch: UADChannelConfig) -> String {
        let device = UADInputDiscovery.shared.deviceNames[ch.deviceId] ?? "Device \(ch.deviceId)"
        return "\(device) · \(ch.label)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("채널", selection: $selectedChannelId) {
                    ForEach(sortedChannels) { ch in
                        Text(channelLabel(ch)).tag(Optional(ch.id))
                    }
                }
                .frame(maxWidth: 360)

                Spacer()

                if service.isLoadingCatalog {
                    ProgressView().controlSize(.small)
                    Text("플러그인 목록 로딩…").font(.caption).foregroundColor(.secondary)
                }

                Button(action: { service.refreshSlots() }) {
                    Label("새로고침", systemImage: "arrow.clockwise")
                }
                .help("엔진에서 슬롯 상태 다시 가져오기 (Console에서 바꾼 값 반영)")
            }
            .padding()

            Divider()

            if store.channels.isEmpty {
                ContentUnavailableView(label: {
                    Label("발견된 채널 없음", systemImage: "questionmark.circle")
                }, description: {
                    Text("UAD Console이 실행 중인지 확인하고 뮤트채널 설정에서 새로고침을 누르세요.")
                })
                .padding()
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(0..<UADInsertService.totalSlots, id: \.self) { idx in
                            if idx == UADInsertService.consoleVisibleSlots {
                                HStack {
                                    Text("Console에 안 보이는 칸").font(.caption).foregroundColor(.secondary)
                                    VStack { Divider() }
                                }
                                .padding(.top, 8)
                            }
                            UADInsertSlotRow(slotIndex: idx)
                        }
                    }
                    .padding()
                }
            }
        }
        .frame(minWidth: 560, minHeight: 520)
        .onAppear {
            service.loadCatalogIfNeeded()
            if selectedChannelId == nil {
                selectedChannelId = (store.monitoredChannels.first ?? sortedChannels.first)?.id
            }
            applySelection()
        }
        .onChange(of: selectedChannelId) { _, _ in applySelection() }
    }

    private func applySelection() {
        guard let id = selectedChannelId,
              let ch = store.channels.first(where: { $0.id == id }),
              let inputId = ch.inputIds.first else { return }
        // 스테레오 링크 채널은 왼쪽 input 에 인서트가 걸림
        service.select(deviceId: ch.deviceId, inputId: inputId)
    }
}

// MARK: - 슬롯 한 줄

private struct UADInsertSlotRow: View {
    let slotIndex: Int
    @ObservedObject var service: UADInsertService = .shared

    @State private var expanded = false
    @State private var paramFilter = ""

    private var slot: UADInsertSlot? { service.slots[slotIndex] }
    private var isHiddenSlot: Bool { slotIndex >= UADInsertService.consoleVisibleSlots }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if expanded, let slot = slot, !slot.isEmpty {
                paramList
            }
        }
        .padding(8)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(6)
        .onChange(of: slot?.effectName) { _, _ in
            // 플러그인이 바뀌면 파라미터 다시
            paramFilter = ""
            if expanded { service.loadParams(slot: slotIndex) }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("\(slotIndex + 1)")
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
                .frame(width: 18, alignment: .trailing)

            if let slot = slot, !slot.isEmpty {
                Button(action: toggleExpanded) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .frame(width: 12)
                }
                .buttonStyle(.plain)

                Toggle("", isOn: Binding(
                    get: { slot.power },
                    set: { service.setPower(slot: slotIndex, on: $0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help("전원")

                Text(service.plugin(named: slot.effectName)?.shortName ?? slot.effectName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundColor(slot.power ? .primary : .secondary)

                Spacer()

                presetMenu(slot)

                if isHiddenSlot {
                    Button(role: .destructive, action: { service.remove(slot: slotIndex) }) {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("이 칸 비우기")
                }
            } else if slot == nil {
                Text("…").foregroundColor(.secondary)
                Spacer()
            } else if isHiddenSlot {
                pluginMenu
                Spacer()
            } else {
                Text("비어 있음 (Console에서 넣기)").foregroundColor(.secondary)
                Spacer()
            }
        }
    }

    private func toggleExpanded() {
        expanded.toggle()
        if expanded && service.params[slotIndex] == nil {
            service.loadParams(slot: slotIndex)
        }
    }

    // MARK: 플러그인 넣기 (카테고리별 서브메뉴)

    private var pluginMenu: some View {
        Menu("플러그인 넣기…") {
            let grouped = Dictionary(grouping: service.catalog, by: { $0.category })
            ForEach(grouped.keys.sorted(), id: \.self) { cat in
                Menu(cat) {
                    ForEach(grouped[cat] ?? []) { p in
                        Button(p.shortName) { service.load(p, into: slotIndex) }
                    }
                }
            }
        }
        .disabled(service.catalog.isEmpty)
        .fixedSize()
    }

    // MARK: 프리셋

    @ViewBuilder
    private func presetMenu(_ slot: UADInsertSlot) -> some View {
        let presets = service.plugin(named: slot.effectName)?.presets ?? []
        if !presets.isEmpty {
            Menu(slot.preset.isEmpty ? "프리셋" : slot.preset) {
                ForEach(presets, id: \.self) { name in
                    Button(name) { service.setPreset(slot: slotIndex, name: name) }
                }
            }
            .frame(maxWidth: 200)
        }
    }

    // MARK: 파라미터

    @ViewBuilder
    private var paramList: some View {
        if let params = service.params[slotIndex] {
            let filtered = paramFilter.isEmpty
                ? params
                : params.filter { $0.name.localizedCaseInsensitiveContains(paramFilter) }

            VStack(alignment: .leading, spacing: 4) {
                if params.count > 12 {
                    TextField("파라미터 검색 (\(params.count)개)", text: $paramFilter)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
                ForEach(filtered) { p in
                    HStack(spacing: 8) {
                        Text(p.name)
                            .font(.caption)
                            .lineLimit(1)
                            .frame(width: 130, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { p.normalized },
                                set: { service.setParam(slot: slotIndex, paramId: p.id, normalized: $0, final: false) }
                            ),
                            in: 0...1,
                            onEditingChanged: { editing in
                                if !editing {
                                    let v = service.params[slotIndex]?.first(where: { $0.id == p.id })?.normalized ?? p.normalized
                                    service.setParam(slot: slotIndex, paramId: p.id, normalized: v, final: true)
                                }
                            }
                        )
                        .controlSize(.small)
                        Text(p.display)
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                            .frame(width: 80, alignment: .trailing)
                    }
                }
            }
            .padding(.leading, 30)
        } else {
            HStack {
                ProgressView().controlSize(.small)
                Text("파라미터 불러오는 중…").font(.caption).foregroundColor(.secondary)
            }
            .padding(.leading, 30)
        }
    }
}

#Preview {
    UADInsertsView()
        .frame(width: 640, height: 600)
}
