//
//  ClickableHostingView.swift
//  miniWSM
//
//  NSMenuItem.view 로 사용할 SwiftUI 호스팅 뷰. 기본 NSHostingView는 클릭 이벤트를
//  소비해서 NSMenuItem.action 이 발화되지 않으므로, mouseUp을 가로채서 직접
//  enclosingMenuItem 의 action을 dispatch + 메뉴 닫음.
//

import Cocoa
import SwiftUI

class ClickableHostingView<Content: View>: NSHostingView<Content> {
    /// true면 클릭 후 메뉴 닫음 (기본 false — toggle류는 열린 채 유지)
    var dismissesMenuOnClick: Bool = false

    override func mouseUp(with event: NSEvent) {
        guard let item = enclosingMenuItem else {
            super.mouseUp(with: event)
            return
        }
        if dismissesMenuOnClick {
            item.menu?.cancelTracking()
        }
        if let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
        }
    }
}
