//
//  DeviceListViewController.swift
//  miniWSM
//
//  Created by Sieg on 4/26/25.
//

import Cocoa

// MARK: - 장치 목록 뷰 컨트롤러
class DeviceListViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private var tableView: NSTableView!
    private var addButton: NSButton!
    private var removeButton: NSButton!
    private var scanButton: NSButton!
    private var mappingButton: NSButton!
    private var devices: [DeviceInfo] = []
    
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 650, height: 400)) // 창 크기 확대
        setupUI()
        loadDevices()
    }
    
    private func setupUI() {
        // 테이블 뷰 설정
        let scrollView = NSScrollView(frame: NSRect(x: 20, y: 60, width: view.frame.width - 40, height: view.frame.height - 100))
        scrollView.borderType = .bezelBorder
        scrollView.autoresizingMask = [.width, .height]
        
        tableView = NSTableView()
        tableView.delegate = self
        tableView.dataSource = self
        tableView.autoresizingMask = [.width, .height]
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle // 컬럼 자동 크기 조절
        
        // 컬럼 설정
        let nameColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("nameColumn"))
        nameColumn.title = "장치 이름"
        nameColumn.width = 180
        nameColumn.minWidth = 120 // 최소 너비 설정
        tableView.addTableColumn(nameColumn)
        
        let ipColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ipColumn"))
        ipColumn.title = "IP 주소"
        ipColumn.width = 140
        ipColumn.minWidth = 100 // 최소 너비 설정
        tableView.addTableColumn(ipColumn)
        
        let typeColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("typeColumn"))
        typeColumn.title = "유형"
        typeColumn.width = 100
        typeColumn.minWidth = 80 // 최소 너비 설정
        tableView.addTableColumn(typeColumn)
        
        let enabledColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("enabledColumn"))
        enabledColumn.title = "활성"
        enabledColumn.width = 120
        enabledColumn.minWidth = 80 // 최소 너비 설정
        tableView.addTableColumn(enabledColumn)
        
        let lastSeenColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("lastSeenColumn"))
        lastSeenColumn.title = "마지막 연결"
        lastSeenColumn.width = 140
        lastSeenColumn.minWidth = 120 // 최소 너비 설정
        tableView.addTableColumn(lastSeenColumn)
        
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        view.addSubview(scrollView)
        
        // 버튼 설정
        scanButton = NSButton(frame: NSRect(x: 20, y: 20, width: 100, height: 24))
        scanButton.title = "장치 스캔"
        scanButton.bezelStyle = .rounded
        scanButton.target = self
        scanButton.action = #selector(scanDevices)
        view.addSubview(scanButton)
        
        addButton = NSButton(frame: NSRect(x: 130, y: 20, width: 100, height: 24))
        addButton.title = "수동 추가"
        addButton.bezelStyle = .rounded
        addButton.target = self
        addButton.action = #selector(addDevice)
        view.addSubview(addButton)
        
        removeButton = NSButton(frame: NSRect(x: 240, y: 20, width: 100, height: 24))
        removeButton.title = "삭제"
        removeButton.bezelStyle = .rounded
        removeButton.target = self
        removeButton.action = #selector(removeDevice)
        view.addSubview(removeButton)

        mappingButton = NSButton(frame: NSRect(x: 350, y: 20, width: 100, height: 24))
        mappingButton.title = "매핑 설정"
        mappingButton.bezelStyle = .rounded
        mappingButton.target = self
        mappingButton.action = #selector(showMappingDialog)
        view.addSubview(mappingButton)

        let doneButton = NSButton(frame: NSRect(x: view.frame.width - 120, y: 20, width: 100, height: 24))
        doneButton.title = "완료"
        doneButton.bezelStyle = .rounded
        doneButton.target = self
        doneButton.action = #selector(doneButtonClicked)
        doneButton.autoresizingMask = .minXMargin // 창 크기가 변경될 때 오른쪽에 고정
        view.addSubview(doneButton)
        
        // 창 크기가 변경될 때 UI 요소 조정
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowResized),
            name: NSWindow.didResizeNotification,
            object: nil
        )
    }
    
    @objc func windowResized() {
        // 창 크기 변경 시 테이블 크기 자동 조정
        tableView.sizeToFit()
    }
    
    func loadDevices() {
        devices = DeviceManager.shared.getRegisteredDevices()
        tableView.reloadData()
    }
    
    @objc func scanDevices() {
        let scanner = DeviceScannerWindowController()
        scanner.showWindow(nil)
        scanner.startScan()
        
        // 스캔 윈도우가 닫힐 때 장치 목록 새로고침 - NSWindow.willCloseNotification 사용
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(refreshDeviceList),
                                               name: NSWindow.willCloseNotification,
                                               object: scanner.window)
    }
    
    @objc func refreshDeviceList() {
        loadDevices()
    }
    
    @objc func addDevice() {
        let alert = NSAlert()
        alert.messageText = "장치 수동 추가"
        alert.informativeText = "장치 정보를 입력하세요:"
        
        // 수직 스택을 위한 컨테이너
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        
        // 이름 필드
        let nameLabel = NSTextField(labelWithString: "장치 이름:")
        nameLabel.frame = NSRect(x: 0, y: 90, width: 100, height: 24)
        
        let nameField = NSTextField(frame: NSRect(x: 110, y: 90, width: 180, height: 24))
        nameField.placeholderString = "예: 충전기1"
        
        // IP 주소 필드
        let ipLabel = NSTextField(labelWithString: "IP 주소:")
        ipLabel.frame = NSRect(x: 0, y: 60, width: 100, height: 24)
        
        let ipField = NSTextField(frame: NSRect(x: 110, y: 60, width: 180, height: 24))
        ipField.placeholderString = "예: 192.168.0.150"
        
        // 장치 유형 선택
        let typeLabel = NSTextField(labelWithString: "장치 유형:")
        typeLabel.frame = NSRect(x: 0, y: 30, width: 100, height: 24)
        
        let typePopup = NSPopUpButton(frame: NSRect(x: 110, y: 30, width: 180, height: 24))
        typePopup.addItems(withTitles: ["충전기", "수신기"])
        
        // 활성화 체크박스
        let enabledCheck = NSButton(checkboxWithTitle: "활성화", target: nil, action: nil)
        enabledCheck.frame = NSRect(x: 110, y: 0, width: 180, height: 24)
        enabledCheck.state = .on
        
        // 컨테이너에 추가
        container.addSubview(nameLabel)
        container.addSubview(nameField)
        container.addSubview(ipLabel)
        container.addSubview(ipField)
        container.addSubview(typeLabel)
        container.addSubview(typePopup)
        container.addSubview(enabledCheck)
        
        alert.accessoryView = container
        alert.addButton(withTitle: "추가")
        alert.addButton(withTitle: "취소")
        
        if alert.runModal() == .alertFirstButtonReturn {
            // 입력 검증
            guard !nameField.stringValue.isEmpty, !ipField.stringValue.isEmpty else {
                let errorAlert = NSAlert()
                errorAlert.messageText = "오류"
                errorAlert.informativeText = "모든 필드를 입력해주세요."
                errorAlert.runModal()
                return
            }
            
            // 장치 정보 생성
            let deviceType: DeviceType = typePopup.indexOfSelectedItem == 0 ? .charger : .receiver
            let deviceInfo = DeviceInfo(
                name: nameField.stringValue,
                ipAddress: ipField.stringValue,
                type: deviceType == .charger ? "charger" : "receiver",
                lastSeen: Date(),
                isEnabled: enabledCheck.state == .on
            )
            
            // 장치 등록
            DeviceManager.shared.registerDevice(device: deviceInfo)
            
            // 목록 새로고침
            loadDevices()
            
            // 설정 변경 알림
            NotificationCenter.default.post(name: NSNotification.Name("SettingsChanged"), object: nil)
        }
    }
    
    @objc func removeDevice() {
        let selectedRow = tableView.selectedRow
        guard selectedRow >= 0, selectedRow < devices.count else {
            let alert = NSAlert()
            alert.messageText = "오류"
            alert.informativeText = "삭제할 장치를 선택해주세요."
            alert.runModal()
            return
        }
        
        let device = devices[selectedRow]
        
        let alert = NSAlert()
        alert.messageText = "장치 삭제"
        alert.informativeText = "정말로 '\(device.name)' 장치를 삭제하시겠습니까?"
        alert.addButton(withTitle: "삭제")
        alert.addButton(withTitle: "취소")
        
        if alert.runModal() == .alertFirstButtonReturn {
            // 장치 삭제
            DeviceManager.shared.unregisterDevice(ipAddress: device.ipAddress)
            
            // 목록 새로고침
            loadDevices()
            
            // 설정 변경 알림
            NotificationCenter.default.post(name: NSNotification.Name("SettingsChanged"), object: nil)
        }
    }
    
    // MARK: - 채널-시리얼 매핑 다이얼로그

    @objc func showMappingDialog() {
        let selectedRow = tableView.selectedRow
        guard selectedRow >= 0, selectedRow < devices.count else {
            let alert = NSAlert()
            alert.messageText = "오류"
            alert.informativeText = "매핑을 설정할 수신기를 선택해주세요."
            alert.runModal()
            return
        }

        let device = devices[selectedRow]
        guard device.deviceType == .receiver else {
            let alert = NSAlert()
            alert.messageText = "오류"
            alert.informativeText = "매핑 설정은 수신기에만 가능합니다."
            alert.runModal()
            return
        }

        // 현재 매핑 가져오기
        let currentMappings = DeviceManager.shared.getChannelMappings(receiverIP: device.ipAddress)
        let detectedSerials = DeviceManager.shared.detectedSerials

        // 다이얼로그 구성
        let alert = NSAlert()
        alert.messageText = "채널-마이크 매핑 설정"
        alert.informativeText = "수신기: \(device.displayName) (\(device.ipAddress))"

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 350, height: 120))

        // 채널 1 드롭다운
        let ch1Label = NSTextField(labelWithString: "채널 1:")
        ch1Label.frame = NSRect(x: 0, y: 90, width: 60, height: 24)
        container.addSubview(ch1Label)

        let ch1Popup = NSPopUpButton(frame: NSRect(x: 70, y: 88, width: 270, height: 26))
        configureMappingPopup(ch1Popup, currentSerial: currentMappings[1], detectedSerials: detectedSerials, allMappings: currentMappings, excludeChannel: 2)
        container.addSubview(ch1Popup)

        // 채널 2 드롭다운
        let ch2Label = NSTextField(labelWithString: "채널 2:")
        ch2Label.frame = NSRect(x: 0, y: 55, width: 60, height: 24)
        container.addSubview(ch2Label)

        let ch2Popup = NSPopUpButton(frame: NSRect(x: 70, y: 53, width: 270, height: 26))
        configureMappingPopup(ch2Popup, currentSerial: currentMappings[2], detectedSerials: detectedSerials, allMappings: currentMappings, excludeChannel: 1)
        container.addSubview(ch2Popup)

        // 안내 텍스트
        let hintLabel = NSTextField(labelWithString: "* 마이크를 충전기에 꽂으면 자동 감지됩니다")
        hintLabel.frame = NSRect(x: 0, y: 15, width: 350, height: 18)
        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        container.addSubview(hintLabel)

        alert.accessoryView = container
        alert.addButton(withTitle: "저장")
        alert.addButton(withTitle: "새로고침")
        alert.addButton(withTitle: "취소")

        let response = alert.runModal()

        if response == .alertFirstButtonReturn {
            // 저장
            saveMappingFromPopups(receiverIP: device.ipAddress, ch1Popup: ch1Popup, ch2Popup: ch2Popup, detectedSerials: detectedSerials)
        } else if response == .alertSecondButtonReturn {
            // 새로고침: 충전기에서 시리얼 재조회 후 다이얼로그 다시 표시
            refreshDetectedSerials { [weak self] in
                DispatchQueue.main.async {
                    self?.showMappingDialog()
                }
            }
        }
        // 취소는 아무것도 안함
    }

    private func configureMappingPopup(_ popup: NSPopUpButton, currentSerial: String?, detectedSerials: [String: String], allMappings: [Int: String], excludeChannel: Int) {
        popup.removeAllItems()
        popup.addItem(withTitle: "미설정")

        // 감지된 시리얼 목록 추가
        for (serial, deviceType) in detectedSerials.sorted(by: { $0.key < $1.key }) {
            var title = "\(serial) (\(deviceType))"

            // 다른 채널에 이미 매핑된 시리얼인지 확인
            if let mappedSerial = allMappings[excludeChannel], mappedSerial == serial {
                title += " (사용 중)"
            }

            popup.addItem(withTitle: title)
        }

        // 현재 매핑된 시리얼이 있으면 선택
        if let currentSerial = currentSerial {
            for i in 0..<popup.numberOfItems {
                if popup.item(at: i)?.title.hasPrefix(currentSerial) == true {
                    popup.selectItem(at: i)
                    break
                }
            }

            // 감지 목록에 없는 시리얼이 매핑되어 있으면 직접 추가
            if popup.indexOfSelectedItem == 0 && !currentSerial.isEmpty {
                let title = "\(currentSerial) (저장됨)"
                popup.addItem(withTitle: title)
                popup.selectItem(withTitle: title)
            }
        }
    }

    private func saveMappingFromPopups(receiverIP: String, ch1Popup: NSPopUpButton, ch2Popup: NSPopUpButton, detectedSerials: [String: String]) {
        // 채널 1 매핑
        let ch1Index = ch1Popup.indexOfSelectedItem
        if ch1Index == 0 {
            DeviceManager.shared.removeChannelSerialMapping(receiverIP: receiverIP, channel: 1)
        } else {
            // 선택된 타이틀에서 시리얼 추출 (첫 번째 공백 전까지가 시리얼)
            if let serial = extractSerial(from: ch1Popup.titleOfSelectedItem) {
                DeviceManager.shared.setChannelSerialMapping(receiverIP: receiverIP, channel: 1, serial: serial)
            }
        }

        // 채널 2 매핑
        let ch2Index = ch2Popup.indexOfSelectedItem
        if ch2Index == 0 {
            DeviceManager.shared.removeChannelSerialMapping(receiverIP: receiverIP, channel: 2)
        } else {
            if let serial = extractSerial(from: ch2Popup.titleOfSelectedItem) {
                DeviceManager.shared.setChannelSerialMapping(receiverIP: receiverIP, channel: 2, serial: serial)
            }
        }

        // 설정 변경 알림
        NotificationCenter.default.post(name: NSNotification.Name("SettingsChanged"), object: nil)
    }

    private func extractSerial(from title: String?) -> String? {
        guard let title = title else { return nil }
        // "5234003206 (EW-DX SKM)" 또는 "5234003206 (저장됨)" 형태에서 시리얼 추출
        let parts = title.components(separatedBy: " ")
        guard let serial = parts.first, !serial.isEmpty, serial != "미설정" else { return nil }
        return serial
    }

    private func refreshDetectedSerials(completion: @escaping () -> Void) {
        // 충전기 클라이언트들에서 bay serial 재조회
        let chargers = DeviceManager.shared.getDevicesByType(.charger)
        guard !chargers.isEmpty else {
            completion()
            return
        }

        DeviceManager.shared.clearDetectedSerials()

        let group = DispatchGroup()
        for charger in chargers {
            group.enter()
            let client = DeviceClient(deviceInfo: charger)
            client.connect()
            client.queryBayStatus { bays in
                DeviceManager.shared.updateDetectedSerials(bays: bays)
                client.disconnect()
                group.leave()
            }
        }

        group.notify(queue: .main) {
            completion()
        }
    }

    @objc func doneButtonClicked() {
        self.view.window?.close()
    }
    
    // MARK: - NSTableViewDataSource
    
    func numberOfRows(in tableView: NSTableView) -> Int {
        return devices.count
    }
    
    // MARK: - NSTableViewDelegate
    
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < devices.count else { return nil }
        
        let device = devices[row]
        let identifier = tableColumn?.identifier.rawValue ?? ""
        let cellIdentifier = NSUserInterfaceItemIdentifier("\(identifier)Cell")
        
        var cell = tableView.makeView(withIdentifier: cellIdentifier, owner: self) as? NSTableCellView
        
        if cell == nil {
            cell = NSTableCellView()
            cell?.identifier = cellIdentifier
            
            if identifier == "enabledColumn" {
                let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleDeviceEnabled(_:)))
                checkbox.tag = row
                checkbox.translatesAutoresizingMaskIntoConstraints = false
                
                cell?.addSubview(checkbox)
                
                NSLayoutConstraint.activate([
                    checkbox.leadingAnchor.constraint(equalTo: cell!.leadingAnchor, constant: 10),
                    checkbox.centerYAnchor.constraint(equalTo: cell!.centerYAnchor)
                ])
            } else {
                let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: tableColumn?.width ?? 100, height: 17))
                textField.isEditable = false
                textField.isBordered = false
                textField.drawsBackground = false
                textField.translatesAutoresizingMaskIntoConstraints = false
                
                cell?.addSubview(textField)
                cell?.textField = textField
                
                NSLayoutConstraint.activate([
                    textField.leadingAnchor.constraint(equalTo: cell!.leadingAnchor),
                    textField.trailingAnchor.constraint(equalTo: cell!.trailingAnchor),
                    textField.centerYAnchor.constraint(equalTo: cell!.centerYAnchor)
                ])
            }
        }
        
        // 셀 내용 업데이트
        switch identifier {
        case "nameColumn":
            cell?.textField?.stringValue = device.name
            
        case "ipColumn":
            cell?.textField?.stringValue = device.ipAddress
            
        case "typeColumn":
            cell?.textField?.stringValue = device.deviceType.description
            
        case "enabledColumn":
            if let checkbox = cell?.subviews.first as? NSButton {
                checkbox.state = device.isEnabled ? .on : .off
                checkbox.tag = row
            }
            
        case "lastSeenColumn":
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .short
            cell?.textField?.stringValue = formatter.string(from: device.lastSeen)
            
        default:
            cell?.textField?.stringValue = ""
        }
        
        return cell
    }
    
    @objc func toggleDeviceEnabled(_ sender: NSButton) {
        let row = sender.tag
        guard row < devices.count else { return }
        
        var device = devices[row]
        device.isEnabled = sender.state == .on
        
        // 장치 정보 업데이트
        DeviceManager.shared.registerDevice(device: device)
        
        // 목록 새로고침
        loadDevices()
        
        // 설정 변경 알림
        NotificationCenter.default.post(name: NSNotification.Name("SettingsChanged"), object: nil)
    }
}
