//
//  LoggingSystem.swift
//  miniWSM
//
//  Created by Sieg on 4/27/25.
//

import Foundation
import os

/// Enhanced logging system for SSC protocol communication
class SSCLogger {
    static let shared = SSCLogger()
    // Log categories
    enum Category: String {
        case network = "📡"
        case device = "📱"
        case battery = "🔋"
        case audio = "🔊"
        case error = "❌"
        case warning = "⚠️"
        case success = "✅"
        case info = "ℹ️"
        case debug = "🔍"
        case cycle = "🔄"

        /// os_log category 이름 (이모지 rawValue는 predicate로 못 거른다)
        var name: String {
            switch self {
            case .network: return "network"
            case .device:  return "device"
            case .battery: return "battery"
            case .audio:   return "audio"
            case .error:   return "error"
            case .warning: return "warning"
            case .success: return "success"
            case .info:    return "info"
            case .debug:   return "debug"
            case .cycle:   return "cycle"
            }
        }
    }

    // MARK: - os_log 싱크
    //
    // print()만으로는 .app으로 실행했을 때 stdout이 /dev/null로 가서 진단이 전부 사라진다.
    // (실제로 디스플레이 슬립 회귀를 쫓을 때 `log show --predicate 'process == "miniWSM"'`가
    //  텅 비어 있어서 조사가 크게 지연됐다.) 통합 로그에는 항상 남긴다.
    //
    //   log show --last 1h --predicate 'subsystem == "com.lucidtool.miniWSM"' --info --debug

    private static let osLogSubsystem = "com.lucidtool.miniWSM"

    private static let osLoggers: [String: os.Logger] = {
        var loggers: [String: os.Logger] = [:]
        let all: [Category] = [.network, .device, .battery, .audio, .error,
                               .warning, .success, .info, .debug, .cycle]
        for category in all {
            loggers[category.name] = os.Logger(subsystem: osLogSubsystem, category: category.name)
        }
        return loggers
    }()

    private static func emitToOSLog(_ message: String, category: Category, level: Level) {
        guard let logger = osLoggers[category.name] else { return }
        switch level {
        case .error:            logger.error("\(message, privacy: .public)")
        case .warning:          logger.warning("\(message, privacy: .public)")
        case .info:             logger.info("\(message, privacy: .public)")
        case .debug, .verbose:  logger.debug("\(message, privacy: .public)")
        }
    }
    
    // Log levels
    enum Level: Int {
        case error = 0
        case warning = 1
        case info = 2
        case debug = 3
        case verbose = 4
        
        var shouldLog: Bool {
            return self.rawValue <= SSCLogger.logLevel.rawValue
        }
    }
    
    // MARK: - Configuration
    
    /// Current log level (can be changed at runtime)
    static var logLevel: Level = .info
    
    /// Whether to display timestamps
    static var showTimestamps = true
    
    /// Whether to collapse duplicate messages
    static var collapseDuplicates = true
    
    /// Whether to compress network messages
    static var compressNetworkMessages = true
    
    // MARK: - State Tracking
    
    /// Queue for thread-safe logging operations
    private static let logQueue = DispatchQueue(label: "com.ssclogger.queue", attributes: .concurrent)
    
    /// Last log message for duplicate detection
    private static var lastMessage: String?
    
    /// Count of repeated messages
    private static var repeatCount = 0
    
    /// Active network requests for progress tracking (requestId → (address, startTime))
    private static var activeRequests: [String: (address: String, startTime: Date)] = [:]
    
    /// 도트 애니메이션 관련 변수 추가
    private static var isProgressLine = false
    private static var dotCount = 0
    
    /// Format a timestamp
    private static var timestamp: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: Date())
    }
    
    // MARK: - Public Logging Methods
    
    /// Log a message with a category and level
    static func log(_ message: String, category: Category = .info, level: Level = .info) {
        // shouldLog 게이트보다 앞에서 내보낸다. 콘솔 verbosity(logLevel)와 무관하게
        // 통합 로그에는 항상 남아야 사후 진단이 가능하다. os_log 자체가 레벨 필터링을 한다.
        emitToOSLog(message, category: category, level: level)

        guard level.shouldLog else { return }

        logQueue.async(flags: .barrier) {
            // 진행중인 점 애니메이션이 있으면 줄 바꿈
            if isProgressLine {
                print("")
                isProgressLine = false
                dotCount = 0
            }
            
            let prefix = showTimestamps ? "\(timestamp) \(category.rawValue) " : "\(category.rawValue) "
            let fullMessage = "\(prefix)\(message)"
            
            if collapseDuplicates && fullMessage == lastMessage {
                // Duplicate message detected
                repeatCount += 1
                
                // Replace the last line in the console with the updated count
                print("\r\(fullMessage) (x\(repeatCount))", terminator: "")
            } else {
                // New message
                if repeatCount > 0 {
                    // Start a new line if we were tracking duplicates
                    print("")
                }
                print(fullMessage)
                lastMessage = fullMessage
                repeatCount = 1
            }
        }
    }
    
    /// Log network request with special handling for multiple similar requests
    static func logNetworkRequest(_ address: String, message: String, requestId: String) {
        logQueue.async(flags: .barrier) {
            // Store request for progress tracking
            activeRequests[requestId] = (address: address, startTime: Date())

            // 30초 이상 된 오래된 요청 자동 정리
            let now = Date()
            activeRequests = activeRequests.filter { now.timeIntervalSince($0.value.startTime) < 30.0 }

            // 디버그 레벨 미만이면 진행 표시 출력 안 함 (콘솔 오염 방지)
            guard Level.debug.shouldLog else { return }

            if compressNetworkMessages {
                // 첫 번째 요청만 전체 로그 출력, 이후는 진행 표시 점만 찍음
                if !isProgressLine {
                    // 첫 요청일 경우 줄 시작
                    print("\(timestamp) 📡 전송 중", terminator: "")
                    isProgressLine = true
                    dotCount = 0
                } else {
                    // 기존 줄에 점만 추가
                    print(".", terminator: "")
                    dotCount += 1
                    
                    // 너무 많은 점이 쌓이면 새 줄 시작
                    if dotCount > 30 {
                        print("")
                        print("\(timestamp) 📡 전송 계속 중", terminator: "")
                        dotCount = 0
                    }
                }
            } else {
                SSCLogger.log("Sending to \(address): \(message)", category: .network, level: .debug)
            }
        }
    }
    
    /// Log network progress (for long operations)
    static func logNetworkProgress(_ requestId: String) {
        SSCLogger.logQueue.async {
            guard SSCLogger.compressNetworkMessages else { return }
            guard SSCLogger.activeRequests[requestId] != nil else { return }
            
            // Just print a dot to show progress
            if SSCLogger.isProgressLine {
                print(".", terminator: "")
                SSCLogger.dotCount += 1
            }
        }
    }
    
    /// Log network response
    static func logNetworkResponse(_ requestId: String, response: String, error: Error? = nil) {
        SSCLogger.logQueue.async(flags: .barrier) {
            // Get the original request address
            guard let entry = SSCLogger.activeRequests.removeValue(forKey: requestId) else {
                // If no matching request found, just log the response
                if let error = error {
                    // Call log on main thread to avoid nested async calls
                    DispatchQueue.main.async {
                        SSCLogger.log("Response error: \(error.localizedDescription)", category: .error, level: .warning)
                    }
                } else {
                    DispatchQueue.main.async {
                        SSCLogger.log("Response: \(response)", category: .network, level: .debug)
                    }
                }
                return
            }
            let address = entry.address

            if let error = error {
                // 에러 시 현재 프로그레스 줄 종료
                if SSCLogger.isProgressLine {
                    print(" ❌")
                    SSCLogger.isProgressLine = false
                    SSCLogger.dotCount = 0
                }
                
                DispatchQueue.main.async {
                    SSCLogger.log("Failed [\(requestId.prefix(4))] \(address): \(error.localizedDescription)", category: .error, level: .warning)
                }
            } else if SSCLogger.compressNetworkMessages {
                // 마지막 요청 응답인 경우 점 애니메이션 줄 완료 (debug 레벨일 때만)
                if Level.debug.shouldLog,
                   SSCLogger.activeRequests.isEmpty && SSCLogger.isProgressLine {
                    print(" ✓")
                    SSCLogger.isProgressLine = false
                    SSCLogger.dotCount = 0
                }
            } else {
                DispatchQueue.main.async {
                    SSCLogger.log("Received from \(address): \(response)", category: .network, level: .debug)
                }
            }
        }
    }
    
    // Specific logging helpers
    
    static func logBatteryStatus(deviceName: String, level: Int, isCharging: Bool = false) {
        let status = isCharging ? "charging" : "discharging"
        let emoji = getBatteryEmoji(level: level, charging: isCharging)
        SSCLogger.log("\(deviceName): \(emoji) \(level)% (\(status))", category: .battery, level: .debug)
    }

    static func logCycleStart(cycleNumber: Int) {
        SSCLogger.log("Cycle #\(cycleNumber) started", category: .cycle, level: .debug)
    }

    static func logCycleComplete(cycleNumber: Int, successful: Bool) {
        let category: Category = successful ? .success : .error
        // 실패는 보이게, 성공은 디버그
        let lvl: Level = successful ? .debug : .warning
        SSCLogger.log("Cycle #\(cycleNumber) completed \(successful ? "successfully" : "with errors")", category: category, level: lvl)
    }
    
    // MARK: - Helper Methods
    
    /// Get battery emoji based on level and charging status
    private static func getBatteryEmoji(level: Int, charging: Bool) -> String {
        let batterySymbol: String
        
        if charging {
            batterySymbol = "⚡"
        } else if level <= 5 {
            batterySymbol = "🪫"
        } else if level <= 20 {
            batterySymbol = "🔴"
        } else if level <= 50 {
            batterySymbol = "🟡"
        } else {
            batterySymbol = "🟢"
        }
        
        return batterySymbol
    }
}
