import Foundation
import IOBluetooth
import FlutterMacOS

// MARK: - Bluetooth Classic SPP Server (RFCOMM)
// هذا الكلاس ينشئ سيرفر بلوتوث كلاسيكي (SPP) على macOS
// عشان تطبيقات POS على أندرويد تقدر ترسل بيانات طباعة

class BluetoothSPPServer: NSObject {
    
    private var sdpServiceRecord: IOBluetoothSDPServiceRecord?
    private var incomingNotification: IOBluetoothUserNotification?
    private var anyChannelNotification: IOBluetoothUserNotification?
    private var rfcommChannel: IOBluetoothRFCOMMChannel?
    private var channelID: BluetoothRFCOMMChannelID = 0
    
    private var dataBuffer = Data()
    private var flushTimer: Timer?
    private let flushDelay: TimeInterval = 0.5
    
    // Callbacks
    var onDataReceived: ((Data) -> Void)?
    var onStatusChanged: ((String) -> Void)?
    var onConnectionChanged: ((Bool, String) -> Void)?
    
    private var isRunning = false
    private var serviceName = "Bluetooth Printer"
    
    deinit {
        stop()
    }
    
    func start(name: String) -> Bool {
        if isRunning {
            stop()
        }
        
        serviceName = name
        onStatusChanged?("SPP: بدء تشغيل خدمة البلوتوث الكلاسيكي...")
        NSLog("SPP: Starting with name: \(name)")
        
        // 0. تسجيل للاستماع لأي قناة RFCOMM واردة (fallback عام)
        anyChannelNotification = IOBluetoothRFCOMMChannel.register(
            forChannelOpenNotifications: self,
            selector: #selector(anyRFCOMMChannelOpened(_:channel:)),
            withChannelID: 0,
            direction: kIOBluetoothUserNotificationChannelDirectionIncoming
        )
        NSLog("SPP: Registered for ANY RFCOMM channel notifications")
        
        // 1. إنشاء SDP Service Record لخدمة Serial Port (SPP)
        guard let record = publishSDPService(name: name) else {
            onStatusChanged?("❌ SPP: فشل إنشاء خدمة SDP")
            return false
        }
        
        sdpServiceRecord = record
        NSLog("SPP: SDP Service published successfully")
        
        // 2. الحصول على رقم قناة RFCOMM
        let result = record.getRFCOMMChannelID(&channelID)
        if result != kIOReturnSuccess {
            NSLog("SPP: getRFCOMMChannelID failed: \(result)")
            onStatusChanged?("❌ SPP: فشل الحصول على Channel ID")
            cleanup()
            return false
        }
        
        NSLog("SPP: Got RFCOMM Channel ID: \(channelID)")
        
        // 3. تسجيل للاستماع لاتصالات واردة على القناة المحددة
        incomingNotification = IOBluetoothRFCOMMChannel.register(
            forChannelOpenNotifications: self,
            selector: #selector(rfcommChannelOpened(_:channel:)),
            withChannelID: channelID,
            direction: kIOBluetoothUserNotificationChannelDirectionIncoming
        )
        
        if incomingNotification == nil {
            NSLog("SPP: WARNING - Failed to register for channel \(channelID) notifications")
            // نكمل لأن عندنا anyChannelNotification كـ fallback
        } else {
            NSLog("SPP: Registered for RFCOMM channel \(channelID) notifications")
        }
        
        isRunning = true
        
        onStatusChanged?("✅ SPP: جاهز كـ \"\(name)\" (RFCOMM Ch: \(channelID))")
        NSLog("SPP: Server started on RFCOMM channel \(channelID)")
        
        return true
    }
    
    func stop() {
        flushTimer?.invalidate()
        flushTimer = nil
        
        // تفريغ البيانات المتبقية
        if !dataBuffer.isEmpty {
            onDataReceived?(dataBuffer)
            dataBuffer.removeAll()
        }
        
        rfcommChannel?.setDelegate(nil)
        rfcommChannel?.close()
        rfcommChannel = nil
        
        incomingNotification?.unregister()
        incomingNotification = nil
        
        anyChannelNotification?.unregister()
        anyChannelNotification = nil
        
        if let record = sdpServiceRecord {
            let _ = record.remove()
            sdpServiceRecord = nil
        }
        
        isRunning = false
        NSLog("SPP: Server stopped")
    }
    
    private func cleanup() {
        if let record = sdpServiceRecord {
            let _ = record.remove()
        }
        sdpServiceRecord = nil
        incomingNotification?.unregister()
        incomingNotification = nil
        anyChannelNotification?.unregister()
        anyChannelNotification = nil
        isRunning = false
    }
    
    // MARK: - SDP Service Record
    
    private func publishSDPService(name: String) -> IOBluetoothSDPServiceRecord? {
        // بناء SDP Dictionary لخدمة Serial Port Profile
        // UUID 0x1101 = SerialPort
        // الـ format لازم يتبع Apple's IOBluetooth SDP dictionary format بالضبط
        
        let sppUUID = IOBluetoothSDPUUID(uuid16: 0x1101)! // Serial Port
        let l2capUUID = IOBluetoothSDPUUID(uuid16: 0x0100)! // L2CAP
        let rfcommUUID = IOBluetoothSDPUUID(uuid16: 0x0003)! // RFCOMM
        
        // Browsing Group - عشان يظهر في البحث
        let publicBrowseGroupUUID = IOBluetoothSDPUUID(uuid16: 0x1002)!
        
        // Protocol Descriptor List - RFCOMM channel parameter
        // الطريقة الصحيحة لتحديد RFCOMM channel في IOBluetooth SDP:
        // DataElementType 1 = unsigned int, DataElementSize 1 = 2 bytes (UInt8 equivalent in SDP)
        let rfcommParams: [String: Any] = [
            "DataElementSize": NSNumber(value: 1),
            "DataElementType": NSNumber(value: 1),
            "DataElementValue": NSNumber(value: 0)  // 0 = auto-assign channel
        ]
        
        let serviceDict: NSDictionary = [
            // Service Class ID List (attribute 0x0001)
            "0001 - ServiceClassIDList": [sppUUID] as [IOBluetoothSDPUUID],
            
            // Protocol Descriptor List (attribute 0x0004)
            "0004 - ProtocolDescriptorList": [
                [l2capUUID] as [Any],
                [rfcommUUID, rfcommParams] as [Any]
            ] as [[Any]],
            
            // Browse Group List (attribute 0x0005) - مهم عشان يظهر في البحث
            "0005 - BrowseGroupList": [publicBrowseGroupUUID] as [IOBluetoothSDPUUID],
            
            // Service Name (attribute 0x0100)
            "0100 - ServiceName*": name
        ]
        
        NSLog("SPP: Publishing SDP with dict: \(serviceDict)")
        
        let record = IOBluetoothSDPServiceRecord.publishedServiceRecord(with: serviceDict as! [String: Any])
        
        if let record = record {
            NSLog("SPP: SDP published OK, attributes: \(record.attributes ?? [:])")
            
            // طباعة تفاصيل الـ record
            var ch: BluetoothRFCOMMChannelID = 0
            let res = record.getRFCOMMChannelID(&ch)
            NSLog("SPP: Record RFCOMM channel: \(ch), result: \(res)")
        } else {
            NSLog("SPP: SDP publish FAILED")
        }
        
        return record
    }
    
    // MARK: - RFCOMM Channel Notifications
    
    @objc func rfcommChannelOpened(_ notification: IOBluetoothUserNotification, channel: IOBluetoothRFCOMMChannel) {
        NSLog("SPP: ⚡ RFCOMM connection on REGISTERED channel \(channel.getID())!")
        handleNewChannel(channel)
    }
    
    @objc func anyRFCOMMChannelOpened(_ notification: IOBluetoothUserNotification, channel: IOBluetoothRFCOMMChannel) {
        NSLog("SPP: ⚡ RFCOMM connection on ANY channel \(channel.getID())!")
        // فقط نعالج إذا ما كان عندنا اتصال بالفعل
        if rfcommChannel == nil {
            handleNewChannel(channel)
        }
    }
    
    private func handleNewChannel(_ channel: IOBluetoothRFCOMMChannel) {
        NSLog("SPP: handleNewChannel - channel \(channel.getID())")
        
        // إغلاق القناة السابقة إن وجدت
        if let old = rfcommChannel {
            NSLog("SPP: Closing previous channel")
            old.setDelegate(nil)
            old.close()
        }
        
        rfcommChannel = channel
        channel.setDelegate(self)
        
        let deviceName = channel.getDevice()?.name ?? "Unknown"
        let deviceAddress = channel.getDevice()?.addressString ?? "Unknown"
        
        NSLog("SPP: Connected to \(deviceName) [\(deviceAddress)] on channel \(channel.getID())")
        
        DispatchQueue.main.async { [weak self] in
            self?.onConnectionChanged?(true, deviceName)
            self?.onStatusChanged?("🟢 SPP: \(deviceName) متصل (\(deviceAddress))")
        }
    }
}

// MARK: - IOBluetoothRFCOMMChannelDelegate

extension BluetoothSPPServer: IOBluetoothRFCOMMChannelDelegate {
    
    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        guard dataLength > 0, let ptr = dataPointer else { return }
        
        let receivedData = Data(bytes: ptr, count: dataLength)
        NSLog("SPP: Received \(dataLength) bytes")
        
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            
            self.onStatusChanged?("📥 SPP: استلام \(dataLength) بايت")
            
            // تجميع البيانات (تطبيقات POS قد ترسل على دفعات)
            self.dataBuffer.append(receivedData)
            self.flushTimer?.invalidate()
            self.flushTimer = Timer.scheduledTimer(withTimeInterval: self.flushDelay, repeats: false) { [weak self] _ in
                guard let self = self, !self.dataBuffer.isEmpty else { return }
                let allData = self.dataBuffer
                self.dataBuffer.removeAll()
                NSLog("SPP: Flushing \(allData.count) bytes to Flutter")
                self.onDataReceived?(allData)
            }
        }
    }
    
    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        if error == kIOReturnSuccess {
            NSLog("SPP: Channel open complete - success")
            DispatchQueue.main.async { [weak self] in
                self?.onStatusChanged?("✅ SPP: القناة مفتوحة وجاهزة")
            }
        } else {
            NSLog("SPP: Channel open failed: \(error)")
            DispatchQueue.main.async { [weak self] in
                self?.onStatusChanged?("❌ SPP: فشل فتح القناة (\(error))")
            }
        }
    }
    
    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        NSLog("SPP: Channel closed")
        
        // تفريغ البيانات المتبقية
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            
            if !self.dataBuffer.isEmpty {
                let remaining = self.dataBuffer
                self.dataBuffer.removeAll()
                self.onDataReceived?(remaining)
            }
            
            self.rfcommChannel = nil
            self.onConnectionChanged?(false, "")
            self.onStatusChanged?("🔴 SPP: الاتصال انقطع - بانتظار اتصال جديد...")
        }
    }
    
    func rfcommChannelWriteComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status error: IOReturn) {
        // لو نحتاج نرسل رد للجهاز مستقبلاً
        NSLog("SPP: Write complete (status: \(error))")
    }
    
    func rfcommChannelQueueSpaceAvailable(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        // القناة جاهزة لإرسال المزيد من البيانات
        NSLog("SPP: Queue space available")
    }
}
