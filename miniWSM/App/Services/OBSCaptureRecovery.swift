//
//  OBSCaptureRecovery.swift
//  miniWSM
//
//  디스플레이 절전 복귀 후 OBS "macOS 화면 캡처"(ScreenCaptureKit) 소스가
//  마지막 프레임에 멈춘 채 남는 문제를 자동 복구한다.
//
//  원인 (2026-12-22 실측 + OBS 소스 확인):
//  - 모니터가 잠드는 순간 SCK가 스트림을 끊고 OBS 로그에
//    "[ mac-screencapture ]: Stream stopped as no capture source was not found." 를 남긴다.
//  - OBS는 capture_failed 플래그만 세우고 자동 재시작하지 않는다 (재구성 콜백 없음).
//  - 눈 아이콘 토글·같은 설정 재적용으로는 안 풀린다. 속성 창의 "Restart capture"
//    버튼(property "reactivate_capture")만 스트림을 새로 만든다 — 사용자가 수동으로 확인함.
//
//  동작:
//  - screensDidWake 후 **디스플레이가 안정될 때까지** 기다렸다가 OBS WebSocket(v5)으로 붙어서
//    screen_capture 계열 입력마다 PressInputPropertiesButton("reactivate_capture")를 보낸다.
//    안정 조건: wake 후 최소 10초 + 마지막 디스플레이 재구성 후 4초 무변화 (최대 60초 대기).
//    그 뒤 15초에 한 번 더 보낸다 (정상이면 OBS 쪽 no-op).
//  - 고정 4s/10s/20s 였던 1차 구현은 실패 (2026-12-24 23:01 OBS 로그):
//    4s 시도는 재시작에 성공했지만 직후 DQHD 제거(복귀 ~2.5s 후, ~5초간)로 다시 끊겼고,
//    10s 시도는 재구성 도중이라 "init_screen_stream: Invalid target display ID" →
//    OBS가 capture_failed=false·disp=NULL 상태로 남아 버튼이 비활성(이후 시도 전부 no-op)이 됐다.
//    즉 재구성 중 한 번이라도 누르면 그 뒤로는 복구 불가 → 안정화 후 첫 시도가 핵심.
//  - OBS 쪽 콜백은 capture_failed가 아니면 아무것도 하지 않으므로(경고 로그만) 정상 캡처를 끊지 않는다.
//  - OBS 미실행 / WebSocket 서버 꺼짐이면 조용히 건너뛴다.
//  - 비밀번호는 저장하지 않고 OBS의 obs-websocket config.json에서 매번 읽는다 (샌드박스 OFF 전제).
//  - 다른 소스·씬·녹화/방송 상태·오디오는 건드리지 않는다.
//

import Cocoa
import CryptoKit

final class OBSCaptureRecovery {
    static let shared = OBSCaptureRecovery()

    private static let obsBundleID = "com.obsproject.obs-studio"
    private static let inputKindPrefix = "screen_capture"
    private static let buttonName = "reactivate_capture"
    private static let minDelayAfterWake: TimeInterval = 10
    private static let quietAfterReconfig: TimeInterval = 4
    private static let maxWait: TimeInterval = 60
    private static let followUpDelay: TimeInterval = 15
    /// 디스플레이 재구성 콜백이 마지막으로 온 시각 (메인 스레드에서만 읽고 씀)
    fileprivate static var lastReconfigAt = Date.distantPast
    private static let sessionTimeout: TimeInterval = 8

    private var wakeObserver: NSObjectProtocol?
    private var pending: [DispatchWorkItem] = []
    private var waitTimer: Timer?
    private var reconfigRegistered = false

    func start() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleRecovery()
        }
        if !reconfigRegistered {
            CGDisplayRegisterReconfigurationCallback(obsRecoveryReconfigCallback, nil)
            reconfigRegistered = true
        }
        SSCLogger.log("OBS 캡처 복구 감시 시작", category: .info, level: .debug)
    }

    func stop() {
        if let o = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
            wakeObserver = nil
        }
        if reconfigRegistered {
            CGDisplayRemoveReconfigurationCallback(obsRecoveryReconfigCallback, nil)
            reconfigRegistered = false
        }
        cancelPending()
    }

    private func cancelPending() {
        waitTimer?.invalidate()
        waitTimer = nil
        pending.forEach { $0.cancel() }
        pending.removeAll()
    }

    /// 메뉴 등에서 수동으로 한 번 실행할 때도 쓸 수 있다.
    func recoverNow() {
        Task { await Self.pressRestart(label: "수동") }
    }

    // MARK: - 스케줄

    private func scheduleRecovery() {
        cancelPending()
        guard Self.isOBSRunning() else { return }
        let wakeAt = Date()
        // 1초마다 안정 조건 확인 → 만족하면 첫 시도 + 후속 1회
        waitTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let now = Date()
            let sinceWake = now.timeIntervalSince(wakeAt)
            let quiet = now.timeIntervalSince(Self.lastReconfigAt)
            let stable = sinceWake >= Self.minDelayAfterWake && quiet >= Self.quietAfterReconfig
            guard stable || sinceWake >= Self.maxWait else { return }
            timer.invalidate()
            self.waitTimer = nil
            let label = "wake+\(Int(sinceWake))s" + (stable ? "" : "(안정 대기 초과)")
            Task { await Self.pressRestart(label: label) }
            let item = DispatchWorkItem {
                Task { await Self.pressRestart(label: "wake+\(Int(sinceWake + Self.followUpDelay))s 후속") }
            }
            self.pending.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.followUpDelay, execute: item)
        }
    }

    private static func isOBSRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: obsBundleID).isEmpty
    }

    // MARK: - obs-websocket 설정

    private struct WSConfig {
        let port: Int
        let password: String?
    }

    private static func readConfig() -> WSConfig? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/obs-studio/plugin_config/obs-websocket/config.json")
        guard let data = try? Data(contentsOf: url),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (obj["server_enabled"] as? Bool) == true
        else { return nil }
        let port = (obj["server_port"] as? Int) ?? 4455
        let authRequired = (obj["auth_required"] as? Bool) ?? true
        return WSConfig(port: port, password: authRequired ? (obj["server_password"] as? String) : nil)
    }

    // MARK: - 복구 실행

    private enum RecoveryError: Error, CustomStringConvertible {
        case protocolError(String)
        case requestFailed(String, String)
        var description: String {
            switch self {
            case .protocolError(let s): return "프로토콜 오류: \(s)"
            case .requestFailed(let t, let c): return "\(t) 실패: \(c)"
            }
        }
    }

    private static func pressRestart(label: String) async {
        guard isOBSRunning() else { return }
        guard let cfg = readConfig(), let url = URL(string: "ws://127.0.0.1:\(cfg.port)") else {
            SSCLogger.log("OBS WebSocket 서버가 꺼져 있어 캡처 복구 건너뜀 (\(label))", category: .warning, level: .info)
            return
        }

        let task = URLSession.shared.webSocketTask(with: url)
        // receive()에는 타임아웃이 없으므로 세션 전체에 워치독을 건다. cancel 시 대기 중인 receive가 throw.
        let watchdog = DispatchWorkItem { task.cancel(with: .goingAway, reason: nil) }
        DispatchQueue.global().asyncAfter(deadline: .now() + sessionTimeout, execute: watchdog)
        task.resume()
        defer {
            watchdog.cancel()
            task.cancel(with: .normalClosure, reason: nil)
        }

        do {
            // 1) Hello (op 0) → Identify (op 1) → Identified (op 2)
            let hello = try await receiveJSON(task)
            guard (hello["op"] as? Int) == 0, let hd = hello["d"] as? [String: Any] else {
                throw RecoveryError.protocolError("Hello 없음")
            }
            var identify: [String: Any] = ["rpcVersion": 1, "eventSubscriptions": 0]
            if let auth = hd["authentication"] as? [String: Any],
               let challenge = auth["challenge"] as? String,
               let salt = auth["salt"] as? String {
                guard let pw = cfg.password, !pw.isEmpty else {
                    throw RecoveryError.protocolError("인증 필요하지만 비밀번호 없음")
                }
                identify["authentication"] = authString(password: pw, salt: salt, challenge: challenge)
            }
            try await sendJSON(task, ["op": 1, "d": identify])
            let identified = try await receiveJSON(task)
            guard (identified["op"] as? Int) == 2 else {
                throw RecoveryError.protocolError("Identify 거부 (비밀번호 확인)")
            }

            // 2) screen_capture 계열 입력 찾기
            let list = try await request(task, "GetInputList", [:])
            let inputs = (list["inputs"] as? [[String: Any]]) ?? []
            let targets = inputs.filter { (($0["inputKind"] as? String) ?? "").hasPrefix(inputKindPrefix) }
            if targets.isEmpty {
                SSCLogger.log("OBS에 macOS 화면 캡처 입력 없음 (\(label))", category: .info, level: .debug)
                return
            }

            // 3) Restart capture 버튼 누르기 — 실패 상태가 아니면 OBS 쪽에서 no-op
            for t in targets {
                let name = (t["inputName"] as? String) ?? "?"
                var reqData: [String: Any] = ["propertyName": buttonName]
                if let uuid = t["inputUuid"] as? String { reqData["inputUuid"] = uuid } else { reqData["inputName"] = name }
                do {
                    _ = try await request(task, "PressInputPropertiesButton", reqData)
                    SSCLogger.log("OBS 캡처 재시작 요청 보냄: \(name) (\(label))", category: .info, level: .info)
                } catch {
                    // 버튼이 비활성(= 캡처 정상)이라 거절되는 경우도 여기로 온다
                    SSCLogger.log("OBS 캡처 재시작 요청 거절/무시: \(name) (\(label)) — \(error)", category: .info, level: .debug)
                }
            }
        } catch {
            SSCLogger.log("OBS 캡처 복구 실패 (\(label)): \(error)", category: .warning, level: .info)
        }
    }

    // MARK: - obs-websocket v5 헬퍼

    private static func authString(password: String, salt: String, challenge: String) -> String {
        let secret = Data(SHA256.hash(data: Data((password + salt).utf8))).base64EncodedString()
        return Data(SHA256.hash(data: Data((secret + challenge).utf8))).base64EncodedString()
    }

    private static func sendJSON(_ task: URLSessionWebSocketTask, _ obj: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: obj)
        guard let s = String(data: data, encoding: .utf8) else {
            throw RecoveryError.protocolError("JSON 인코딩")
        }
        try await task.send(.string(s))
    }

    private static func receiveJSON(_ task: URLSessionWebSocketTask) async throws -> [String: Any] {
        let msg = try await task.receive()
        let data: Data
        switch msg {
        case .string(let s): data = Data(s.utf8)
        case .data(let d): data = d
        @unknown default: throw RecoveryError.protocolError("알 수 없는 메시지")
        }
        guard let obj = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw RecoveryError.protocolError("JSON 디코딩")
        }
        return obj
    }

    /// Request (op 6) 보내고 같은 requestId의 RequestResponse (op 7)를 기다린다.
    private static func request(_ task: URLSessionWebSocketTask,
                                _ type: String,
                                _ data: [String: Any]) async throws -> [String: Any] {
        let id = UUID().uuidString
        try await sendJSON(task, ["op": 6, "d": ["requestType": type, "requestId": id, "requestData": data]])
        while true {
            let msg = try await receiveJSON(task)
            guard (msg["op"] as? Int) == 7,
                  let d = msg["d"] as? [String: Any],
                  (d["requestId"] as? String) == id
            else { continue }
            let status = d["requestStatus"] as? [String: Any]
            guard (status?["result"] as? Bool) == true else {
                let comment = (status?["comment"] as? String) ?? "code \(status?["code"] ?? "?")"
                throw RecoveryError.requestFailed(type, comment)
            }
            return (d["responseData"] as? [String: Any]) ?? [:]
        }
    }
}

/// CGDisplay 재구성 콜백 (C 함수 포인터라 전역). 시각만 기록한다.
private func obsRecoveryReconfigCallback(_ display: CGDirectDisplayID,
                                         _ flags: CGDisplayChangeSummaryFlags,
                                         _ userInfo: UnsafeMutableRawPointer?) {
    DispatchQueue.main.async { OBSCaptureRecovery.lastReconfigAt = Date() }
}
