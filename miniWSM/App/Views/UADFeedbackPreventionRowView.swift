//
//  UADFeedbackPreventionRowView.swift
//  miniWSM
//
//  메뉴의 "피드백방지" 토글 row. muter를 직접 관찰해서 메뉴가 열린 채로도 라이브 갱신.
//

import SwiftUI

struct UADFeedbackPreventionRowView: View {
    @ObservedObject private var muter: UADChannelMuter = .shared

    private var allMuted: Bool {
        let targets = UADChannelMuter.nonHandhelds
        guard !targets.isEmpty else { return false }
        return targets.allSatisfy { muter.isTrueMuted($0) }
    }

    var body: some View {
        HStack(spacing: 0) {
            // 좌측 체크 컬럼 (true면 ON) — 채널 row와 동일 정렬
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(Color.accentColor.opacity(allMuted ? 1.0 : 0))
                .frame(width: 18, alignment: .center)

            Text("피드백방지")
                .font(.system(size: 13))
                .foregroundColor(Color(NSColor.controlTextColor))
                .frame(width: 92, alignment: .leading)

            // 스피커 아이콘 — 채널 row의 링크 아이콘과 같은 컬럼 위치
            Image(systemName: allMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 11))
                .foregroundColor(Color(NSColor.controlTextColor))
                .frame(width: 14, alignment: .center)

            Spacer()
        }
        .frame(height: 24)
        .frame(minWidth: 240, alignment: .leading)
    }
}
