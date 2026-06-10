//
//  UADTempoBridgeRowView.swift
//  miniWSM
//
//  메뉴의 "Tempo 브릿지" 토글 row. 채널 row들과 동일 layout.
//  체크(18) → 라벨(92) → 아이콘(14) → BPM(우측, 수신 시).
//

import SwiftUI

struct UADTempoBridgeRowView: View {
    @ObservedObject private var bridge: UADTempoBridge = .shared

    var body: some View {
        HStack(spacing: 0) {
            // 체크 컬럼 (다른 row와 동일 폭)
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(Color.accentColor.opacity(bridge.isEnabled ? 1.0 : 0))
                .frame(width: 18, alignment: .center)

            Text("Tempo 브릿지")
                .font(.system(size: 13))
                .foregroundColor(Color(NSColor.controlTextColor))
                .frame(width: 92, alignment: .leading)

            // 아이콘 (라벨 뒤, 채널 row의 link 아이콘 위치)
            Image(systemName: bridge.isEnabled ? "metronome.fill" : "metronome")
                .font(.system(size: 11))
                .foregroundColor(Color(NSColor.controlTextColor))
                .frame(width: 14, alignment: .center)

            Spacer()

            // 수신 중 BPM 표시 (우측 끝)
            if bridge.isReceivingClock {
                Text(String(format: "%.0f", bridge.currentBPM))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundColor(Color(NSColor.tertiaryLabelColor))
                    .padding(.trailing, 8)
            }
        }
        .frame(height: 24)
        .frame(minWidth: 240, alignment: .leading)
    }
}
