//
//  UADSnapshotRowView.swift
//  miniWSM
//
//  메뉴의 "Send 상태 스냅샷" 액션 row. 다른 토글 row들과 동일 layout.
//  체크는 빈칸 (액션이라 상태 없음). 라벨 뒤에 카메라 아이콘.
//

import SwiftUI

struct UADSnapshotRowView: View {
    var body: some View {
        HStack(spacing: 0) {
            // 체크 컬럼 (정렬용 빈칸)
            Spacer().frame(width: 18)

            Text("Send 상태 스냅샷")
                .font(.system(size: 13))
                .foregroundColor(Color(NSColor.controlTextColor))
                .frame(width: 92, alignment: .leading)

            Image(systemName: "camera")
                .font(.system(size: 11))
                .foregroundColor(Color(NSColor.controlTextColor))
                .frame(width: 14, alignment: .center)

            Spacer()
        }
        .frame(height: 24)
        .frame(minWidth: 240, alignment: .leading)
    }
}
