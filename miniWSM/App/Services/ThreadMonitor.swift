//
//  ThreadMonitor.swift
//  miniWSM
//
//  스레드 수 모니터링을 위한 유틸리티
//

import Foundation

class ThreadMonitor {
    static let shared = ThreadMonitor()
    private var timer: Timer?
    
    func startMonitoring() {
        timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
            self.logThreadCount()
        }
    }
    
    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }
    
    func logThreadCount() {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_,
                         task_flavor_t(MACH_TASK_BASIC_INFO),
                         $0,
                         &count)
            }
        }
        
        if result == KERN_SUCCESS {
            // 더 정확한 방법: thread_info 사용
            var threads_list: thread_act_array_t?
            var thread_count: mach_msg_type_number_t = 0
            
            let kr = task_threads(mach_task_self_, &threads_list, &thread_count)
            
            if kr == KERN_SUCCESS, let threads = threads_list {
                SSCLogger.log("🧵 현재 스레드 수: \(thread_count)개", category: .debug, level: .debug)

                // 경고: 스레드가 너무 많으면 (이건 .info로 노출)
                if thread_count > 100 {
                    SSCLogger.log("⚠️ 경고: 스레드가 비정상적으로 많습니다! (\(thread_count)개)", category: .warning, level: .warning)
                }
                
                // 메모리 해제
                let size = MemoryLayout<thread_t>.size * Int(thread_count)
                vm_deallocate(mach_task_self_, vm_address_t(bitPattern: threads), vm_size_t(size))
            }
        }
    }
}