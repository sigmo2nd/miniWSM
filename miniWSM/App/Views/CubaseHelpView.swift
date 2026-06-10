//
//  CubaseHelpView.swift
//  miniWSM
//
//  Cubase 디스플레이 절전 이슈 배경 + 보조 설정 안내 (Retrospective Record 버퍼).
//  본 앱이 idle watcher로 강제 슬립을 처리하지만, 일부 환경에서 보조로
//  Cubase 측 설정도 같이 만져두면 좋다는 미검증 보고가 있어 참고용으로 남김.
//

import SwiftUI

struct CubaseHelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {

                Text("Cubase 연동 안내")
                    .font(.title2).bold()

                // ─────  1. 디스플레이 절전  ─────
                Group {
                    Text("1. 디스플레이 절전")
                        .font(.title3).bold()

                    Text("증상").font(.headline)
                    Text("""
Cubase 실행 중에는 macOS 기본 디스플레이 절전이 발동하지 않는다. \
Cubase가 합성 HID 이벤트로 OS의 idle 카운터를 계속 리셋하는 게 원인. \
`pmset -g assertions` 결과상 owner로 잡히지 않아 추적이 까다롭다.
""")

                    Text("본 앱의 해결 방식").font(.headline)
                    Text("""
마우스 위치를 1초 간격으로 폴링한다. Cubase는 마우스 커서를 움직이지 않으므로 \
위치 변화 없음 = 사용자 부재로 간주. 설정한 임계 시간(예: 30분) 동안 \
마우스가 움직이지 않으면 `pmset displaysleepnow`를 호출해 디스플레이를 강제 슬립. \
키보드 입력은 신호로 쓸 수 없다 (Cubase 합성 입력과 진짜 입력 구분 불가).
""")

                    Text("필수 Cubase 설정").font(.headline)
                    Text("""
Retrospective Record 버퍼를 최소값(1000)으로 낮춘다. \
이 값을 줄이면 OS-level idle 차단이 풀려서 본 앱의 watcher가 정상 작동한다. \
공식 문서에는 없는 설정이지만 본 환경에서 필요한 전제 조건이다.
""")

                    Text("위치: Preferences → Record → MIDI → Retrospective Record Buffer Size in Events → 1000")
                        .font(.callout)
                        .foregroundColor(.secondary)

                    if let img = NSImage(named: "CubaseRetrospective") {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 600)
                            .border(Color.secondary.opacity(0.3))
                    }
                }

                Divider()

                // ─────  2. Tempo 브릿지 (Cubase → UAD Console)  ─────
                Group {
                    Text("2. Tempo 브릿지 (Cubase → UAD Console)")
                        .font(.title3).bold()

                    Text("개요").font(.headline)
                    Text("""
Cubase 프로젝트의 템포(자동화 포함)를 MIDI Clock으로 받아서 \
UAD Console의 Tempo로 자동 set한다. 결과: UAD 딜레이/모듈레이션 플러그인이 \
Cubase 템포에 정확히 동기화된다. 직접 BPM 매번 맞추는 일이 사라짐.
""")

                    Text("Cubase 측 설정").font(.headline)
                    Text("""
1. macOS Audio MIDI Setup → MIDI Studio 열기
2. IAC Driver 더블클릭 → "장치가 온라인" 체크
3. Bus 1이 활성화되어 있는지 확인 (없으면 + 버튼으로 추가)
4. Cubase 실행 → Studio (또는 Transport) → Project Synchronization Setup
5. MIDI Clock Destinations 섹션에서 "IAC Driver Bus 1" 체크
6. (옵션) "Always Send MIDI Clock" 체크 — 정지 중에도 송신 (없으면 재생할 때만 동기화)
""")

                    Text("miniWSM 측 설정").font(.headline)
                    Text("""
메뉴 → "Tempo 브릿지" 클릭 → 좌측 ✓ 체크 표시되면 활성. \
Cubase 재생 시 라벨 옆에 현재 BPM이 회색 숫자로 표시됨. \
UAD Console의 Tempo 표시도 함께 따라 변함.
""")

                    Text("동작 특성").font(.headline)
                    Text("""
• MIDI Clock = 24 PPQ, 본 앱은 1마디(96 pulse) 평균으로 jitter 제거
• 정수 ±0.15 BPM 이내면 정수로 snap (예: 164.99 → 165)
• 송신 throttle: 0.5 BPM 변화 미만 또는 0.5초 이내 변경은 무시
• Cubase 정지 시 Clock 송신 멈추면 BPM 갱신도 멈춤 (UAD는 마지막 값 유지)
""")
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

#Preview {
    CubaseHelpView().frame(width: 640, height: 720)
}
