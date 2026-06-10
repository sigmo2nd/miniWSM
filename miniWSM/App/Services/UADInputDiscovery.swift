//
//  UADInputDiscovery.swift
//  miniWSM
//
//  UAD Console에서 디바이스별 모든 input 의 메타데이터(이름, stereo 여부)를 수집.
//  - stereo로 링크된 input 쌍은 하나의 channel로 그룹핑.
//  - 결과를 UADConfigStore에 mergeDiscovered() 로 푸시.
//

import Foundation

class UADInputDiscovery {
    static let shared = UADInputDiscovery()

    private(set) var deviceNames: [Int: String] = [:]
    private var pendingDevices: Set<Int> = []
    private var inputBuffers: [Int: [Int: (name: String, stereo: Bool)]] = [:]

    private init() {}

    /// 모든 디바이스 디스커버리 → UADConfigStore에 결과 머지
    func discoverAll(deviceIds: [Int]) {
        SSCLogger.log("UAD input 디스커버리 시작 (\(deviceIds.count)개 device)", category: .info)
        for did in deviceIds {
            discoverDevice(deviceId: did)
        }
    }

    private func discoverDevice(deviceId: Int) {
        pendingDevices.insert(deviceId)
        inputBuffers[deviceId] = [:]

        // 디바이스 이름 조회
        UADConsoleClient.shared.get("/devices/\(deviceId)") { [weak self] result in
            if case .success(let json) = result,
               let data = json["data"] as? [String: Any],
               let props = data["properties"] as? [String: Any],
               let nameDict = props["DeviceName"] as? [String: Any],
               let name = nameDict["value"] as? String {
                self?.deviceNames[deviceId] = name
            }
        }

        // input 목록 조회
        UADConsoleClient.shared.get("/devices/\(deviceId)/inputs") { [weak self] result in
            guard let self = self,
                  case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let kids = (data["children"] as? [String: Any])?.keys else {
                SSCLogger.log("UAD inputs 조회 실패 (device \(deviceId))", category: .warning)
                self?.finalizeIfReady(deviceId: deviceId, totalExpected: 0)
                return
            }
            let inputIds = kids.compactMap { Int($0) }.sorted()
            for inputId in inputIds {
                self.fetchInputMeta(deviceId: deviceId, inputId: inputId, expectedCount: inputIds.count)
            }
        }
    }

    private func fetchInputMeta(deviceId: Int, inputId: Int, expectedCount: Int) {
        UADConsoleClient.shared.get("/devices/\(deviceId)/inputs/\(inputId)") { [weak self] result in
            guard let self = self else { return }
            var name = "Input \(inputId + 1)"
            var stereo = false
            if case .success(let json) = result,
               let data = json["data"] as? [String: Any],
               let props = data["properties"] as? [String: Any] {
                if let nameDict = props["Name"] as? [String: Any],
                   let n = nameDict["value"] as? String, !n.isEmpty {
                    name = n
                }
                if let stereoDict = props["Stereo"] as? [String: Any] {
                    if let v = stereoDict["value"] as? Int { stereo = v != 0 }
                    if let b = stereoDict["value"] as? Bool { stereo = b }
                }
            }
            self.inputBuffers[deviceId, default: [:]][inputId] = (name, stereo)
            self.finalizeIfReady(deviceId: deviceId, totalExpected: expectedCount)
        }
    }

    private func finalizeIfReady(deviceId: Int, totalExpected: Int) {
        guard let buf = inputBuffers[deviceId], buf.count >= totalExpected else { return }
        // 완성 — stereo 페어링하여 UADChannelConfig 생성
        let configs = buildConfigs(deviceId: deviceId, buffer: buf)
        DispatchQueue.main.async {
            // 다른 디바이스들도 완성되면 합쳐서 머지
            self.pendingDevices.remove(deviceId)
            self.completedConfigs[deviceId] = configs
            if self.pendingDevices.isEmpty {
                let all = self.completedConfigs.values.flatMap { $0 }
                UADConfigStore.shared.mergeDiscovered(all)
                SSCLogger.log("UAD input 디스커버리 완료 (\(all.count)개 채널)", category: .success)
                self.completedConfigs.removeAll()
                self.inputBuffers.removeAll()
            }
        }
    }

    private var completedConfigs: [Int: [UADChannelConfig]] = [:]

    private func buildConfigs(deviceId: Int, buffer: [Int: (name: String, stereo: Bool)]) -> [UADChannelConfig] {
        var result: [UADChannelConfig] = []
        let sortedIds = buffer.keys.sorted()
        var skipNext = false
        for (idx, inputId) in sortedIds.enumerated() {
            if skipNext { skipNext = false; continue }
            guard let info = buffer[inputId] else { continue }

            // stereo면 다음 inputId와 페어링 시도
            if info.stereo, idx + 1 < sortedIds.count {
                let nextInputId = sortedIds[idx + 1]
                if let nextInfo = buffer[nextInputId], nextInfo.stereo {
                    let label = "\(info.name)/\(nextInfo.name)"
                    result.append(UADChannelConfig(
                        id: "dev\(deviceId)-in\(inputId)-\(nextInputId)",
                        deviceId: deviceId,
                        inputIds: [inputId, nextInputId],
                        label: label,
                        isMonitored: false,
                        isAutoMute: false
                    ))
                    skipNext = true
                    continue
                }
            }
            result.append(UADChannelConfig(
                id: "dev\(deviceId)-in\(inputId)",
                deviceId: deviceId,
                inputIds: [inputId],
                label: info.name,
                isMonitored: false,
                isAutoMute: false
            ))
        }
        return result
    }
}
