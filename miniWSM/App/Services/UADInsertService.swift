//
//  UADInsertService.swift
//  miniWSM
//
//  채널 인서트 슬롯 조작 — Console 화면에 안 보이는 5~8번 칸(엔진 슬롯 4~7) 포함.
//
//  엔진 구조 (2026-10-09 M01 실측):
//  - /devices/{d}/inputs/{i}/effects/0~7  → 입력 채널당 슬롯 8개. Console UI는 0~3만 표시.
//  - 4~7번도 신호 경로에 있음 (1176 장착 시 미터 +22dB 확인).
//  - 스테레오 링크 채널은 왼쪽(첫 번째) input 의 effects 에 인서트가 걸림.
//  - /plugins/{n}  → 플러그인 카탈로그 (Name, Categories, Authorized, Preset 목록)
//
//  명령:
//  - 넣기:   set .../effects/{s}/EffectName <플러그인 이름>   (빈 값이면 제거)
//  - 전원:   set .../effects/{s}/Power true|false
//  - 프리셋: set .../effects/{s}/Preset <프리셋 이름>
//  - 파라미터: set .../effects/{s}/parameters/{p}/NormalizedValue <0.0~1.0>
//

import Foundation

struct UADPluginInfo: Identifiable, Hashable {
    let name: String        // EffectName 으로 그대로 사용 (e.g. "UAD UA 1176LN Rev E")
    let category: String
    let presets: [String]
    var id: String { name }

    /// 메뉴 표시용 — "UAD " 접두어 제거
    var shortName: String {
        name.hasPrefix("UAD ") ? String(name.dropFirst(4)) : name
    }
}

struct UADInsertSlot: Identifiable, Equatable {
    let index: Int
    var effectName: String
    var power: Bool
    var preset: String
    var id: Int { index }
    var isEmpty: Bool { effectName.isEmpty }
}

struct UADInsertParam: Identifiable, Equatable {
    let id: String          // parameters 하위 키 ("0", "1", ...)
    let name: String
    var display: String     // StringValue (e.g. "-23.00 dB")
    var normalized: Double  // NormalizedValue 0.0~1.0
}

class UADInsertService: ObservableObject {
    static let shared = UADInsertService()

    static let totalSlots = 8
    static let consoleVisibleSlots = 4

    // MARK: - 외부 관찰 (main 에서만 갱신)

    @Published private(set) var catalog: [UADPluginInfo] = []
    @Published private(set) var isLoadingCatalog = false
    @Published private(set) var slots: [Int: UADInsertSlot] = [:]
    @Published private(set) var params: [Int: [UADInsertParam]] = [:]
    @Published private(set) var deviceId: Int?
    @Published private(set) var inputId: Int?

    private let client = UADConsoleClient.shared
    /// 채널 전환 시 이전 채널 응답이 늦게 도착해 덮어쓰는 것 방지
    private var generation = 0
    private var lastParamSend: [String: Date] = [:]

    private init() {}

    private func effectPath(_ slot: Int) -> String? {
        guard let d = deviceId, let i = inputId else { return nil }
        return "/devices/\(d)/inputs/\(i)/effects/\(slot)"
    }

    // MARK: - 채널 선택

    func select(deviceId: Int, inputId: Int) {
        guard deviceId != self.deviceId || inputId != self.inputId else {
            refreshSlots()   // 같은 채널 재선택(창 다시 열기 등) — 최신 상태만 다시 가져옴
            return
        }
        generation += 1
        self.deviceId = deviceId
        self.inputId = inputId
        slots = [:]
        params = [:]
        refreshSlots()
    }

    func refreshSlots() {
        for s in 0..<Self.totalSlots { refreshSlot(s) }
    }

    private func refreshSlot(_ slot: Int) {
        guard let path = effectPath(slot) else { return }
        let gen = generation
        client.get(path) { [weak self] result in
            guard case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let props = data["properties"] as? [String: Any] else {
                SSCLogger.log("UAD 슬롯 조회 실패: \(path)", category: .warning)
                return
            }
            let s = UADInsertSlot(
                index: slot,
                effectName: Self.stringValue(props, "EffectName") ?? "",
                power: Self.boolValue(props, "Power") ?? false,
                preset: Self.stringValue(props, "Preset") ?? ""
            )
            DispatchQueue.main.async {
                guard let self = self, gen == self.generation else { return }
                self.slots[slot] = s
                if s.isEmpty { self.params[slot] = nil }
            }
        }
    }

    // MARK: - 슬롯 조작

    func load(_ plugin: UADPluginInfo, into slot: Int) {
        guard let path = effectPath(slot) else { return }
        SSCLogger.log("UAD 인서트 장착: \(path) ← \(plugin.name)", category: .audio)
        client.set(path + "/EffectName", value: plugin.name) { [weak self] _ in
            // 인스턴스 생성에 시간이 걸림 — 조금 뒤 재조회
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                self?.params[slot] = nil
                self?.refreshSlot(slot)
            }
        }
    }

    func remove(slot: Int) {
        guard let path = effectPath(slot) else { return }
        SSCLogger.log("UAD 인서트 제거: \(path)", category: .audio)
        client.set(path + "/EffectName", value: "") { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self?.refreshSlot(slot)
            }
        }
    }

    func setPower(slot: Int, on: Bool) {
        guard let path = effectPath(slot) else { return }
        slots[slot]?.power = on
        client.set(path + "/Power", value: on ? "true" : "false") { [weak self] _ in
            self?.refreshSlot(slot)
        }
    }

    func setPreset(slot: Int, name: String) {
        guard let path = effectPath(slot) else { return }
        SSCLogger.log("UAD 프리셋 적용: \(path) ← \(name)", category: .audio)
        client.set(path + "/Preset", value: name) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self?.refreshSlot(slot)
                if self?.params[slot] != nil { self?.loadParams(slot: slot) }
            }
        }
    }

    // MARK: - 파라미터

    func loadParams(slot: Int) {
        guard let path = effectPath(slot) else { return }
        let gen = generation
        client.get(path + "/parameters") { [weak self] result in
            guard let self = self,
                  case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let kids = (data["children"] as? [String: Any])?.keys else { return }
            let ids = kids.compactMap { Int($0) }.sorted().map(String.init)
            var collected: [String: UADInsertParam] = [:]
            for pid in ids {
                self.client.get("\(path)/parameters/\(pid)") { [weak self] r in
                    guard case .success(let pj) = r,
                          let pd = pj["data"] as? [String: Any],
                          let props = pd["properties"] as? [String: Any] else { return }
                    let p = UADInsertParam(
                        id: pid,
                        name: Self.stringValue(props, "Name") ?? pid,
                        display: Self.stringValue(props, "StringValue") ?? "",
                        normalized: Self.doubleValue(props, "NormalizedValue") ?? 0
                    )
                    DispatchQueue.main.async {
                        guard let self = self, gen == self.generation else { return }
                        collected[pid] = p
                        if collected.count == ids.count {
                            self.params[slot] = ids.compactMap { collected[$0] }
                        }
                    }
                }
            }
        }
    }

    /// 슬라이더 드래그 중 연속 호출됨 — 50ms 간격으로만 송신. `final`이면 무조건 송신 후 표시값 갱신.
    func setParam(slot: Int, paramId: String, normalized: Double, final: Bool) {
        guard let path = effectPath(slot) else { return }
        if let idx = params[slot]?.firstIndex(where: { $0.id == paramId }) {
            params[slot]?[idx].normalized = normalized
        }
        let key = "\(slot)/\(paramId)"
        let now = Date()
        if !final, let last = lastParamSend[key], now.timeIntervalSince(last) < 0.05 { return }
        lastParamSend[key] = now

        let pPath = "\(path)/parameters/\(paramId)"
        let value = String(format: "%.6f", normalized)
        guard final else {
            client.set(pPath + "/NormalizedValue", value: value)
            return
        }
        let gen = generation
        client.set(pPath + "/NormalizedValue", value: value) { [weak self] _ in
            self?.client.get(pPath) { r in
                guard case .success(let pj) = r,
                      let pd = pj["data"] as? [String: Any],
                      let props = pd["properties"] as? [String: Any] else { return }
                let display = Self.stringValue(props, "StringValue") ?? ""
                DispatchQueue.main.async {
                    guard let self = self, gen == self.generation,
                          let idx = self.params[slot]?.firstIndex(where: { $0.id == paramId }) else { return }
                    self.params[slot]?[idx].display = display
                }
            }
        }
    }

    // MARK: - 플러그인 카탈로그

    /// 인증된(Authorized) 플러그인만. 222개 개별 get 이라 앱 실행 중 1회만.
    func loadCatalogIfNeeded() {
        guard catalog.isEmpty, !isLoadingCatalog else { return }
        isLoadingCatalog = true
        client.get("/plugins") { [weak self] result in
            guard let self = self,
                  case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let kids = (data["children"] as? [String: Any])?.keys else {
                SSCLogger.log("UAD 플러그인 목록 조회 실패", category: .warning)
                DispatchQueue.main.async { self?.isLoadingCatalog = false }
                return
            }
            let ids = Array(kids)
            var done = 0
            var found: [UADPluginInfo] = []
            for pid in ids {
                self.client.get("/plugins/\(pid)") { [weak self] r in
                    var info: UADPluginInfo?
                    if case .success(let pj) = r,
                       let pd = pj["data"] as? [String: Any],
                       let props = pd["properties"] as? [String: Any],
                       Self.boolValue(props, "Authorized") == true,
                       let name = Self.stringValue(props, "Name"), !name.isEmpty {
                        let presets = ((props["Preset"] as? [String: Any])?["values"] as? [[String: Any]])?
                            .compactMap { $0["value"] as? String } ?? []
                        info = UADPluginInfo(
                            name: name,
                            category: Self.stringValue(props, "Categories") ?? "기타",
                            presets: presets
                        )
                    }
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        done += 1
                        if let info = info { found.append(info) }
                        if done == ids.count {
                            self.catalog = found.sorted { $0.shortName.localizedCaseInsensitiveCompare($1.shortName) == .orderedAscending }
                            self.isLoadingCatalog = false
                            SSCLogger.log("UAD 플러그인 카탈로그: 인증 \(found.count)/\(ids.count)개", category: .success)
                        }
                    }
                }
            }
        }
    }

    func plugin(named name: String) -> UADPluginInfo? {
        catalog.first { $0.name == name }
    }

    // MARK: - JSON 헬퍼 ({"Key": {"type":..., "value":...}})

    private static func stringValue(_ props: [String: Any], _ key: String) -> String? {
        (props[key] as? [String: Any])?["value"] as? String
    }

    private static func boolValue(_ props: [String: Any], _ key: String) -> Bool? {
        let v = (props[key] as? [String: Any])?["value"]
        if let b = v as? Bool { return b }
        if let n = v as? Int { return n != 0 }
        return nil
    }

    private static func doubleValue(_ props: [String: Any], _ key: String) -> Double? {
        let v = (props[key] as? [String: Any])?["value"]
        if let d = v as? Double { return d }
        if let n = v as? NSNumber { return n.doubleValue }
        return nil
    }
}
