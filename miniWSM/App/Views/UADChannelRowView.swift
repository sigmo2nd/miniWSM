//
//  UADChannelRowView.swift
//  miniWSM
//
//  메뉴 안에 들어가는 한 채널 row.
//  좌측: 채널 이름. 우측: send 상태 점들 (AUX 그룹 | CUE 그룹).
//  점은 작고 가운데 정렬 — 빨강 = muted, 초록 = active.
//

import SwiftUI

struct UADChannelRowView: View {
    enum StereoLink { case none, top, bottom }

    let channel: UADChannelMuter.Channel
    let label: String
    var stereoLink: StereoLink = .none

    @ObservedObject private var muter: UADChannelMuter = .shared

    private var auxStates: [Bool] { muter.auxSends(for: channel).map { $0.isMuted } }
    private var cueStates: [Bool] { muter.cueSends(for: channel).map { $0.isMuted } }
    private var isLoading: Bool   { muter.sends(for: channel).isEmpty }
    private var isTrueMuted: Bool { muter.isTrueMuted(channel) }

    private let dotSize: CGFloat = 7
    private let dotSpacing: CGFloat = 5
    private let groupGap: CGFloat = 8

    var body: some View {
        HStack(spacing: 0) {
            // 좌측 체크 컬럼 — true mute된 채널 표시
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(Color.accentColor.opacity(isTrueMuted ? 1.0 : 0))
                .frame(width: 18, alignment: .center)

            Text(label)
                .font(.system(size: 13))
                .foregroundColor(Color(NSColor.controlTextColor))
                .frame(width: 92, alignment: .leading)

            // 스테레오 링크 표시 — 항상 폭 점유 (정렬 유지)
            Image(systemName: "link")
                .font(.system(size: 9))
                .foregroundColor(Color.accentColor.opacity(stereoLink == .none ? 0 : 0.7))
                .frame(width: 14)

            Spacer(minLength: 4)

            if isLoading {
                Text("loading…")
                    .font(.system(size: 11))
                    .foregroundColor(Color(NSColor.tertiaryLabelColor))
                    .padding(.trailing, 14)
            } else {
                HStack(spacing: dotSpacing) {
                    ForEach(Array(auxStates.enumerated()), id: \.offset) { _, muted in
                        Circle()
                            .fill(muted ? Color(NSColor.systemRed) : Color(NSColor.systemGreen))
                            .frame(width: dotSize, height: dotSize)
                    }
                    if !auxStates.isEmpty && !cueStates.isEmpty {
                        Spacer().frame(width: groupGap - dotSpacing)
                    }
                    ForEach(Array(cueStates.enumerated()), id: \.offset) { _, muted in
                        Circle()
                            .fill(muted ? Color(NSColor.systemRed) : Color(NSColor.systemGreen))
                            .frame(width: dotSize, height: dotSize)
                    }
                }
                .padding(.trailing, 14)
            }
        }
        .frame(height: 24)
        .frame(minWidth: 240, alignment: .leading)
    }
}

