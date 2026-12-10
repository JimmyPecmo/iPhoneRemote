import AppKit
import CoreBluetooth
import CoreGraphics

// A foreground-only Bluetooth LE HID peripheral. No global event taps.
final class HID: NSObject, CBPeripheralManagerDelegate {
    var status: ((String) -> Void)?
    private var manager: CBPeripheralManager!
    private var keyboard: CBMutableCharacteristic!
    private var mouse: CBMutableCharacteristic!
    private var consumer: CBMutableCharacteristic!
    private var consumerUsage: UInt16 = 0
    private var consumerTimer: Timer?
    private var pendingMedia: [UInt16] = []
    private var mediaPulseDown = false
    var mediaReady: Bool {
        guard let central = active, let consumer = consumer else { return false }
        return consumer.subscribedCentrals?.contains(where: { $0.identifier == central.identifier }) == true
    }
    var inputStatus: String {
        guard let central = active else { return "Not paired" }
        func ready(_ c: CBMutableCharacteristic?) -> Bool {
            c?.subscribedCentrals?.contains(where: { $0.identifier == central.identifier }) == true
        }
        return "Keyboard: \(ready(keyboard) ? "ready" : "waiting") · Mouse: \(ready(mouse) ? "ready" : "waiting") · Media: \(mediaReady ? "ready" : "NOT subscribed")"
    }
    private var allowNewCentral = false
    private var typingTimer: Timer?
    private var typingBuffer: [(UInt8,UInt8)] = []
    var connected: Bool { active != nil }
    // Relative motion should not be queued behind stale input reports.
    var canSendWheel: Bool { connected && queue.isEmpty }
    @discardableResult func tryScroll(wheel: Int = 0, dx: Int = 0, dy: Int = 0) -> Bool {
        guard let central = active, let c = mouse, enabled, queue.isEmpty,
              c.subscribedCentrals?.contains(where: { $0.identifier == central.identifier }) == true else { return false }
        func byte(_ x: Int) -> UInt8 { UInt8(bitPattern: Int8(max(-127,min(127,x)))) }
        return manager.updateValue(Data([buttons,byte(dx),byte(dy),byte(wheel)]),for:c,onSubscribedCentrals:[central])
    }
    var primaryButtonDown: Bool { buttons & 1 != 0 }
    var connectionChanged: (() -> Void)?
    private var output: CBMutableCharacteristic!
    private var control: CBMutableCharacteristic!
    private var mode: CBMutableCharacteristic!
    private var subscribers = Set<UUID>()
    private var active: CBCentral?
    private var queue: [(Data, CBMutableCharacteristic)] = []
    private var enabled = false
    private var published = false
    private var pendingServices: [CBMutableService] = []
    private var publishing = false
    private var attempt = 0
    private var buttons: UInt8 = 0
    private var modifier: UInt8 = 0
    private var keys = Set<UInt8>()

    override init() {
        super.init()
        manager = CBPeripheralManager(delegate: self, queue: nil)
    }
    private func uuid(_ short: String) -> CBUUID { CBUUID(string: short) }
    private func report(_ id: UInt8, input: Bool) -> CBMutableCharacteristic {
        let c = CBMutableCharacteristic(type: uuid("2A4D"),
            properties: input ? [.read, .notify, .notifyEncryptionRequired] : [.read, .write, .writeWithoutResponse],
            value: nil, permissions: input ? [.readEncryptionRequired] : [.readEncryptionRequired, .writeEncryptionRequired])
        c.descriptors = [CBMutableDescriptor(type: uuid("2908"), value: Data([id, input ? 1 : 2]))]
        return c
    }
    func start(manual: Bool = true) {
        if manual { allowNewCentral = true }
        if publishing { status?("Bluetooth service registration is in progress…"); return }
        if manager.isAdvertising { status?("Advertising — look for iPhoneRemote or your Mac’s Bluetooth name in iPhone AssistiveTouch devices."); return }
        if active != nil { status?("A Bluetooth device is already subscribed. Click Stop to reset."); return }
        enabled = true
        attempt += 1
        let current = attempt
        status?("Start pairing pressed — Bluetooth state: \(manager.state.rawValue)")
        if manager.state == .poweredOn {
            if published { advertise() } else { publish() }
        } else if manager.state == .unauthorized {
            status?("Bluetooth access denied. Check System Settings > Privacy & Security > Bluetooth.")
        } else if manager.state == .poweredOff {
            status?("Bluetooth is off. Turn it on in System Settings.")
        } else {
            status?("Waiting for Bluetooth to become ready (state \(manager.state.rawValue))…")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self = self, self.attempt == current, self.enabled, self.active == nil else { return }
            if self.publishing { self.status?("No service registration callback after 10 seconds. Click Stop and retry.") }
            else if self.manager.isAdvertising { self.status?("Advertising active. On iPhone try AssistiveTouch > Devices > Bluetooth Devices; also look for your Mac’s name.") }
        }
    }
    func stop() {
        release()
        enabled = false
        manager.stopAdvertising()
        manager.removeAllServices()
        published = false
        publishing = false
        pendingServices.removeAll()
        attempt += 1
        active = nil
        connectionChanged?()
        subscribers.removeAll()
        queue.removeAll()
        status?("Stopped. Click Start pairing to advertise again.")
    }
    private func publish() {
        guard enabled, !published, !publishing else { return }
        publishing = true
        manager.removeAllServices()
        keyboard = report(1, input: true)
        mouse = report(2, input: true)
        consumer = report(3, input: true)
        output = report(1, input: false)
        // Keyboard: modifiers, reserved byte, six key usages, LED output.
        // Mouse: three buttons, relative X/Y and vertical wheel.
        let map: [UInt8] = [
            0x05,0x01,0x09,0x06,0xA1,0x01,0x85,0x01,
            0x05,0x07,0x19,0xE0,0x29,0xE7,0x15,0x00,0x25,0x01,
            0x75,0x01,0x95,0x08,0x81,0x02,0x75,0x08,0x95,0x01,0x81,0x01,
            0x05,0x08,0x19,0x01,0x29,0x05,0x95,0x05,0x75,0x01,0x91,0x02,
            0x95,0x01,0x75,0x03,0x91,0x01,
            0x05,0x07,0x19,0x00,0x29,0x65,0x15,0x00,0x25,0x65,
            0x75,0x08,0x95,0x06,0x81,0x00,0xC0,
            0x05,0x01,0x09,0x02,0xA1,0x01,0x85,0x02,0x09,0x01,0xA1,0x00,
            0x05,0x09,0x19,0x01,0x29,0x03,0x15,0x00,0x25,0x01,
            0x75,0x01,0x95,0x03,0x81,0x02,0x75,0x05,0x95,0x01,0x81,0x01,
            0x05,0x01,0x09,0x30,0x09,0x31,0x15,0x81,0x25,0x7F,
            0x75,0x08,0x95,0x02,0x81,0x06,
            // Wheel: 254 counts over 0.2 inch (1270 counts/inch).
            // Unlike X/Y this describes a fine-resolution relative element.
            0x09,0x38,0x35,0xF6,0x45,0x0A,0x65,0x13,0x55,0x0E,
            0x75,0x08,0x95,0x01,0x81,0x06,
            0x35,0x00,0x45,0x00,0x65,0x00,0x55,0x00,0xC0,0xC0,
            // Consumer controls: one 16-bit usage; zero releases.
            0x05,0x0C,0x09,0x01,0xA1,0x01,0x85,0x03,
            0x15,0x00,0x26,0xFF,0x03,0x19,0x00,0x2A,0xFF,0x03,
            0x75,0x10,0x95,0x01,0x81,0x00,0xC0
        ]
        let reportMap = CBMutableCharacteristic(type: uuid("2A4B"), properties: .read, value: Data(map), permissions: .readEncryptionRequired)
        let info = CBMutableCharacteristic(type: uuid("2A4A"), properties: .read, value: Data([0x11,0x01,0,2]), permissions: .readable)
        mode = CBMutableCharacteristic(type: uuid("2A4E"), properties: [.read,.writeWithoutResponse], value: nil, permissions: [.readable,.writeable])
        control = CBMutableCharacteristic(type: uuid("2A4C"), properties: .writeWithoutResponse, value: nil, permissions: .writeEncryptionRequired)
        let service = CBMutableService(type: uuid("00001812-0000-1000-8000-00805F9B34FB"), primary: true)
        service.characteristics = [info, reportMap, mode, control, keyboard, output, mouse, consumer]
        let deviceInfo = CBMutableService(type: uuid("0000180A-0000-1000-8000-00805F9B34FB"), primary: true)
        let manufacturer = CBMutableCharacteristic(type: uuid("2A29"), properties: .read, value: Data("iPhoneRemote".utf8), permissions: .readable)
        let pnp = CBMutableCharacteristic(type: uuid("2A50"), properties: .read, value: Data([2,0,0,0,0,1,0]), permissions: .readable)
        deviceInfo.characteristics = [manufacturer, pnp]
        pendingServices = [deviceInfo, service]
        addNextService()
    }
    private func addNextService() {
        guard enabled, publishing else { return }
        if pendingServices.isEmpty {
            publishing = false
            published = true
            advertise()
            return
        }
        let next = pendingServices.removeFirst()
        status?("Registering Bluetooth service \(next.uuid.uuidString)…")
        manager.add(next)
    }
    private func advertise() {
        guard enabled, published, manager.state == .poweredOn else { return }
        status?("Services registered. Starting Bluetooth advertising…")
        manager.startAdvertising([CBAdvertisementDataLocalNameKey: "iPhoneRemote", CBAdvertisementDataServiceUUIDsKey: [uuid("1812")]])
    }
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        switch peripheral.state {
        case .poweredOn: if enabled { publish() } else { status?("Bluetooth ready. Click Start pairing.") }
        case .unauthorized: status?("Allow Bluetooth access in System Settings.")
        case .poweredOff: published = false; publishing = false; pendingServices.removeAll(); active = nil; subscribers.removeAll(); queue.removeAll(); cancelTyping(); cancelMedia(); connectionChanged?(); status?("Bluetooth is off.")
        case .unsupported: status?("Bluetooth LE peripheral mode unavailable.")
        default: status?("Bluetooth initializing…")
        }
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard enabled, publishing else { return }
        if let error = error {
            let e = error as NSError
            published = false; publishing = false; pendingServices.removeAll()
            status?("Service \(service.uuid.uuidString) failed (\(e.domain) \(e.code)): \(e.localizedDescription)")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.addNextService() }
    }
    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error = error {
            let e = error as NSError
            status?("Advertising failed (\(e.domain) \(e.code)): \(e.localizedDescription)")
        } else { status?("Advertising active. Pair in iPhone Bluetooth or AssistiveTouch > Devices > Bluetooth Devices.") }
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard enabled, characteristic === keyboard || characteristic === mouse || characteristic === consumer else { return }
        if !allowNewCentral, let remembered = UserDefaults.standard.string(forKey: "pairedCentral"), remembered != central.identifier.uuidString { return }
        if let active = active, active.identifier != central.identifier { return }
        active = central
        allowNewCentral = false
        UserDefaults.standard.set(central.identifier.uuidString, forKey: "pairedCentral")
        connectionChanged?()
        subscribers.insert(central.identifier)
        if let c = characteristic as? CBMutableCharacteristic {
            _ = manager.updateValue(Data(repeating: 0, count: c === keyboard ? 8 : (c === consumer ? 2 : 4)), for: c, onSubscribedCentrals: [central])
        }
        manager.stopAdvertising()
        status?("Paired — " + inputStatus)
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard active?.identifier == central.identifier else { return }
        status?("Connection — " + inputStatus)
        if keyboard.subscribedCentrals?.contains(where: { $0.identifier == central.identifier }) != true &&
            mouse.subscribedCentrals?.contains(where: { $0.identifier == central.identifier }) != true &&
            consumer.subscribedCentrals?.contains(where: { $0.identifier == central.identifier }) != true {
            active = nil; subscribers.removeAll(); queue.removeAll(); keys.removeAll(); buttons = 0; modifier = 0
            consumerUsage = 0; cancelTyping(); cancelMedia(); connectionChanged?()
            if enabled && InputPreferences.autoReconnect { advertise(); status?("Disconnected — advertising for your paired iPhone.") }
            else { status?("Disconnected — click Start pairing.") }
        }
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        let value: Data
        if request.characteristic === keyboard { value = keyboardData() }
        else if request.characteristic === mouse { value = Data([buttons,0,0,0]) }
        else if request.characteristic === consumer { value = consumerData(consumerUsage) }
        else if request.characteristic === mode { value = Data([1]) }
        else if request.characteristic === output { value = Data([0]) }
        else { peripheral.respond(to: request, withResult: .attributeNotFound); return }
        guard request.offset <= value.count else { peripheral.respond(to: request, withResult: .invalidOffset); return }
        request.value = Data(value.dropFirst(request.offset))
        peripheral.respond(to: request, withResult: .success)
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        let valid = requests.allSatisfy { $0.offset == 0 && ($0.characteristic === output || $0.characteristic === mode || $0.characteristic === control) && $0.value?.count == 1 }
        peripheral.respond(to: first, withResult: valid ? .success : .invalidAttributeValueLength)
    }
    private func send(_ data: Data, _ c: CBMutableCharacteristic?) {
        guard let c = c, let central = active, enabled,
              c.subscribedCentrals?.contains(where: { $0.identifier == central.identifier }) == true else { return }
        if queue.isEmpty && manager.updateValue(data, for: c, onSubscribedCentrals: [central]) { return }
        queue.append((data,c))
        if queue.count > 96 {
            // Keep final key and button state so no key gets stuck.
            queue = [(keyboardData(),keyboard),(Data([buttons,0,0,0]),mouse),(consumerData(consumerUsage),consumer)]
        }
    }
    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        guard let central = active else { queue.removeAll(); return }
        while let item = queue.first {
            if !peripheral.updateValue(item.0, for: item.1, onSubscribedCentrals: [central]) { break }
            queue.removeFirst()
        }
    }
    private func keyboardData() -> Data {
        var usages = Array(keys.sorted().prefix(6))
        usages += Array(repeating: 0, count: 6-usages.count)
        return Data([modifier,0] + usages)
    }
    private func consumerData(_ usage: UInt16) -> Data { Data([UInt8(truncatingIfNeeded:usage),UInt8(truncatingIfNeeded:usage >> 8)]) }
    func consumerKey(_ usage: UInt16, down: Bool) {
        guard connected else { return }
        if down { consumerUsage = usage }
        else if consumerUsage == usage { consumerUsage = 0 }
        send(consumerData(consumerUsage),consumer)
    }
    func consumerPulse(_ usage: UInt16) {
        guard mediaReady else { status?("Media report not subscribed. Forget the device on iPhone and pair again. " + inputStatus); return }
        guard pendingMedia.count < 20 else { return }
        pendingMedia.append(usage)
        if consumerTimer == nil {
            let timer = Timer(timeInterval:0.065,repeats:true) { [weak self] _ in self?.advanceMedia() }
            consumerTimer = timer
            RunLoop.main.add(timer,forMode:.common)
            advanceMedia()
        }
    }
    private func advanceMedia() {
        guard mediaReady else { cancelMedia(); return }
        guard queue.isEmpty else { return }
        if mediaPulseDown {
            let usage = consumerUsage
            consumerKey(usage,down:false)
            mediaPulseDown = false
            return
        }
        guard !pendingMedia.isEmpty else { consumerTimer?.invalidate(); consumerTimer = nil; return }
        let usage = pendingMedia.removeFirst()
        consumerKey(usage,down:true)
        mediaPulseDown = true
        status?("Media sent: 0x" + String(usage,radix:16) + " · " + inputStatus)
    }
    private func cancelMedia() {
        consumerTimer?.invalidate(); consumerTimer = nil; pendingMedia.removeAll(); mediaPulseDown = false
    }
    func chord(_ usage: UInt8, modifier mods: UInt8) {
        release()
        send(Data([mods,0,usage,0,0,0,0,0]),keyboard)
        send(Data(repeating:0,count:8),keyboard)
    }
    func cancelTyping() { typingTimer?.invalidate(); typingTimer = nil; typingBuffer.removeAll() }
    func typeText(_ strokes: [(UInt8,UInt8)]) {
        guard connected, !strokes.isEmpty else { return }
        release()
        typingBuffer = strokes
        let timer = Timer(timeInterval:0.035,repeats:true) { [weak self] timer in
            guard let self = self, self.connected, !self.typingBuffer.isEmpty else { timer.invalidate(); self?.typingTimer = nil; return }
            guard self.queue.count < 4 else { return }
            let stroke = self.typingBuffer.removeFirst()
            self.send(Data([stroke.1,0,stroke.0,0,0,0,0,0]),self.keyboard)
            self.send(Data(repeating:0,count:8),self.keyboard)
        }
        typingTimer = timer
        RunLoop.main.add(timer,forMode:.common)
    }
    func key(_ event: NSEvent, down: Bool) {
        if down { cancelTyping() }
        guard let usage = Self.keyMap[event.keyCode] else { return }
        if down { keys.insert(usage) } else { keys.remove(usage) }
        send(keyboardData(),keyboard)
    }
    func flags(_ event: NSEvent) {
        let f = event.modifierFlags
        modifier = (f.contains(.control) ? 1 : 0) | (f.contains(.shift) ? 2 : 0) | (f.contains(.option) ? 4 : 0) | (f.contains(.command) ? 8 : 0)
        send(keyboardData(),keyboard)
    }
    func pointer(dx: Int = 0, dy: Int = 0, wheel: Int = 0, button: UInt8? = nil, down: Bool = false) {
        if let b = button { if down { buttons |= b } else { buttons &= ~b } }
        func byte(_ x: Int) -> UInt8 { UInt8(bitPattern: Int8(max(-127,min(127,x)))) }
        send(Data([buttons,byte(dx),byte(dy),byte(wheel)]),mouse)
    }
    func release() {
        cancelTyping(); cancelMedia()
        keys.removeAll(); modifier = 0; buttons = 0; consumerUsage = 0
        // Drop stale queued motion before sending neutral state.
        queue.removeAll()
        send(keyboardData(), keyboard); pointer()
        send(consumerData(0),consumer)
    }
    static let keyMap: [UInt16:UInt8] = [
        0:4,1:22,2:7,3:9,4:11,5:10,6:29,7:27,8:6,9:25,10:100,11:5,12:20,13:26,14:8,15:21,16:28,17:23,
        18:30,19:31,20:32,21:33,22:35,23:34,24:46,25:38,26:36,27:45,28:37,29:39,30:48,31:18,32:24,33:47,
        34:12,35:19,36:40,37:15,38:13,39:52,40:14,41:51,42:49,43:54,44:56,45:17,46:16,47:55,
        48:43,49:44,50:53,51:42,53:41,57:57,65:99,67:85,69:87,71:83,75:84,76:88,78:86,81:103,
        82:98,83:89,84:90,85:91,86:92,87:93,88:94,89:95,91:96,92:97,96:62,97:63,98:64,99:60,
        100:65,101:66,103:68,109:67,111:69,115:74,116:75,117:76,118:61,119:77,120:59,121:78,122:58,
        123:80,124:79,125:81,126:82
    ]
}

enum InputPreferences {
    static let mouseKey = "mouseSensitivity"
    static let scrollKey = "scrollSpeed"
    static let defaultMouse = 0.30
    static let defaultScroll = 0.10
    static func register() { UserDefaults.standard.register(defaults:[mouseKey:defaultMouse,scrollKey:defaultScroll,"naturalScroll":true,"scrollMomentum":false,"trackpadSwipe":false,"cursorLock":true,"hideCursor":true,"autoReconnect":true,"menuBarMode":true,"mediaFunctionKeys":true,"keyboardLayout":0,"exitShortcut":0]) }
    static var natural: Bool { UserDefaults.standard.bool(forKey:"naturalScroll") }
    static var momentum: Bool { UserDefaults.standard.bool(forKey:"scrollMomentum") }
    static var swipe: Bool { UserDefaults.standard.bool(forKey:"trackpadSwipe") }
    static var lock: Bool { UserDefaults.standard.bool(forKey:"cursorLock") }
    static var hide: Bool { UserDefaults.standard.bool(forKey:"hideCursor") }
    static var autoReconnect: Bool { UserDefaults.standard.bool(forKey:"autoReconnect") }
    static var menuBar: Bool { UserDefaults.standard.bool(forKey:"menuBarMode") }
    static var media: Bool { UserDefaults.standard.bool(forKey:"mediaFunctionKeys") }
    static var layout: Int { UserDefaults.standard.integer(forKey:"keyboardLayout") }
    static var shortcut: Int { UserDefaults.standard.integer(forKey:"exitShortcut") }
    static var exitFlags: NSEvent.ModifierFlags { switch shortcut { case 1: return [.control,.option]; case 2: return [.shift,.option]; default: return .option } }
    static var exitName: String { switch shortcut { case 1: return "⌃⌥ Esc"; case 2: return "⇧⌥ Esc"; default: return "⌥ Esc" } }
    static var mouse: Double { UserDefaults.standard.double(forKey:mouseKey) }
    static var scroll: Double { UserDefaults.standard.double(forKey:scrollKey) }
}
enum ClipboardKeys {
    static func encode(_ text:String,layout:Int) -> [(UInt8,UInt8)] {
        var table: [Character:(UInt8,UInt8)] = [:]
        func row(_ chars:String,_ codes:[UInt8],_ mods:UInt8 = 0) {
            for (ch,code) in zip(chars,codes) { table[ch] = (code,mods) }
        }
        let letters = Array(4...29).map { UInt8($0) }
        var alpha = "abcdefghijklmnopqrstuvwxyz"
        if layout == 2 { alpha = "abcdefghijklmnopqrstuvwxzy" }
        if layout == 3 { alpha = "qbcdefghijkl,noparstuvzxyw" }
        row(alpha,letters)
        row(alpha.uppercased(),letters,2)
        row("1234567890",Array(30...39).map { UInt8($0) },layout == 3 ? 2 : 0)
        table[" "] = (44,0); table["\n"] = (40,0); table["\r"] = (40,0); table["\t"] = (43,0)
        if layout == 3 {
            row("&é\"'(-è_çà",Array(30...39).map { UInt8($0) })
            row(",;:!",[16,54,55,56]); row("?./§",[16,54,55,56],2)
            table["m"] = (51,0); table["M"] = (51,2)
        } else if layout == 2 {
            row("!\"§$%&/()=",Array(30...39).map { UInt8($0) },2)
            row("ßü+öä#,. -",[45,47,48,51,52,49,54,55,44,56])
            row("?Ü*ÖÄ';:_",[45,47,48,51,52,49,54,55,56],2)
            table["@"] = (20,64); table["€"] = (8,64)
        } else {
            row(layout == 1 ? "!\"£$%^&*()" : "!@#$%^&*()",Array(30...39).map { UInt8($0) },2)
            row("-=[]\\;',./`",[45,46,47,48,49,51,52,54,55,56,53])
            row("_+{}|:\"<>?~",[45,46,47,48,49,51,52,54,55,56,53],2)
            if layout == 1 { table["@"] = (52,2); table["#"] = (50,0); table["~"] = (50,2); table["\""] = (31,2) }
        }
        return text.compactMap { table[$0] }
    }
}
final class ImmersiveWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
// Pace conventional one-count wheel reports instead of sending accelerated bursts.
// iOS may discard early reports after an idle period; lead-ins are deliberately
// small and only scheduled when real accumulated input reaches one count.
struct WheelPacer {
    private(set) var pending = 0.0
    private var lastAccepted: TimeInterval = -10
    private var lastDirection = 0
    private var lead = 0
    private var primed = false
    mutating func beginGesture() {
        pending = 0; lead = 0; primed = false
    }
    mutating func add(_ delta: Double) {
        guard delta.isFinite, delta != 0 else { return }
        if pending * delta < 0 {
            pending = 0; lead = 0; primed = false
        }
        pending = max(-6,min(6,pending+delta))
    }
    mutating func next(at now: TimeInterval) -> Int? {
        guard abs(pending) >= 1, now-lastAccepted >= 0.015 else { return nil }
        let direction = pending > 0 ? 1 : -1
        if !primed || direction != lastDirection {
            lead = (now-lastAccepted > 0.5 || direction != lastDirection) ? 2 : 0
            primed = true
        }
        return direction
    }
    mutating func accepted(_ direction: Int, at now: TimeInterval) {
        lastAccepted = now; lastDirection = direction
        if lead > 0 { lead -= 1 } else { pending -= Double(direction) }
    }
    mutating func discard() { pending = 0; lead = 0; primed = false }
}

// The small top bezel remains a draggable Mac window handle without
// putting utility controls around the mirrored display.
final class PhoneDragStrip: NSView {
    override func mouseDown(with event: NSEvent) { window?.performDrag(with:event) }
    override func mouseDragged(with event:NSEvent) {}
}
// Explicit resize handle for the borderless phone window. Native edge
// resizing is also constrained by the window delegate.
final class PhoneResizeGrip: NSView {
    var onResize: ((NSRect,NSSize) -> Void)?
    private var initialFrame: NSRect?
    private var initialMouse = NSPoint.zero
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds,cursor:.crosshair) }
    override func mouseDown(with event:NSEvent) {
        initialFrame = window?.frame; initialMouse = NSEvent.mouseLocation
    }
    override func mouseDragged(with event:NSEvent) {
        guard let frame = initialFrame else { return }
        let point = NSEvent.mouseLocation
        onResize?(frame,NSSize(width:frame.width+point.x-initialMouse.x,height:frame.height+initialMouse.y-point.y))
    }
    override func mouseUp(with event:NSEvent) { initialFrame = nil }
    override func draw(_ dirtyRect:NSRect) {
        NSColor(calibratedWhite:0.62,alpha:0.9).setStroke()
        let lines = NSBezierPath(); lines.lineWidth = 1.2
        for offset in [CGFloat(4),CGFloat(8),CGFloat(12)] {
            lines.move(to:NSPoint(x:bounds.maxX-offset,y:2))
            lines.line(to:NSPoint(x:bounds.maxX-2,y:offset))
        }
        lines.stroke()
    }
}

struct PhoneGeometry {
    static let bezelWidth: CGFloat = 16
    static let bezelHeight: CGFloat = 38
    static let portraitRatio: CGFloat = 0.462
    static func size(shortSide:CGFloat,ratio:CGFloat,available:NSSize,minimum:CGFloat) -> NSSize {
        let r = max(0.25,min(4,ratio))
        let shape = r >= 1 ? NSSize(width:r,height:1) : NSSize(width:1,height:1/r)
        let maximum = max(1,min((available.width-bezelWidth)/shape.width,(available.height-bezelHeight)/shape.height))
        let short = min(maximum,max(minimum,shortSide))
        return NSSize(width:short*shape.width+bezelWidth,height:short*shape.height+bezelHeight)
    }
    static func shortSide(for size:NSSize,ratio:CGFloat) -> CGFloat {
        return ratio >= 1 ? max(1,size.height-bezelHeight) : max(1,size.width-bezelWidth)
    }
    static func proposedShortSide(_ proposed:NSSize,from current:NSSize,ratio:CGFloat) -> CGFloat {
        let w = max(1,proposed.width-bezelWidth), h = max(1,proposed.height-bezelHeight)
        let oldW = max(1,current.width-bezelWidth), oldH = max(1,current.height-bezelHeight)
        let fromWidth = ratio >= 1 ? w/ratio : w
        let fromHeight = ratio >= 1 ? h : h*ratio
        return abs(w/oldW-1) >= abs(h/oldH-1) ? fromWidth : fromHeight
    }
}

final class PhoneHintView: NSTextField {
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
}

final class Pad: NSView {
    let hid: HID
    private var tracking: NSTrackingArea?
    private var focused = false
    var onExit: (() -> Void)?
    var onSettings: (() -> Void)?
    var onCaptureChanged: ((Bool) -> Void)?
    var phoneStyle = false
    weak var mirror: ScreenMirror?
    override func layout() {
        super.layout()
        if let mirror = mirror, mirror.layer.superlayer === layer { mirror.resize(to:bounds) }
    }
    private var remainderX = 0.0
    private var remainderY = 0.0
    private var wheel = WheelPacer()
    private var scrollTimer: Timer?
    private var swipeActive = false
    private var swipeX = 0.0
    private var swipeY = 0.0
    private var lastScrollTime: TimeInterval = 0
    private var gestureEnded = false
    private var scrollInputCount = 0
    private var scrollSentCount = 0
    private var scrollBusyCount = 0
    var scrollDiagnostic: String {
        "Trackpad events: \(scrollInputCount) · wheel reports: \(scrollSentCount) · BLE busy: \(scrollBusyCount)"
    }
    private func finishSwipe() {
        if swipeActive { swipeActive = false; hid.pointer(button:1,down:false) }
        swipeX = 0; swipeY = 0
    }
    private var cursorLocked = false
    private var cursorHidden = false
    private var captureAttempted = false
    var isControlling: Bool { focused && captureAttempted && window?.isKeyWindow == true }
    private func resetMotion() {
        finishSwipe()
        remainderX = 0; remainderY = 0; wheel = WheelPacer()
        lastScrollTime = 0; gestureEnded = false
        scrollTimer?.invalidate(); scrollTimer = nil
    }
    func beginCapture() {
        guard focused, window?.isKeyWindow == true, hid.connected, !captureAttempted else { return }
        captureAttempted = true
        if InputPreferences.lock { cursorLocked = CGAssociateMouseAndMouseCursorPosition(0) == .success }
        if InputPreferences.hide && (cursorLocked || !InputPreferences.lock) { NSCursor.hide(); cursorHidden = true }
        onCaptureChanged?(true)
    }
    func endCapture() {
        if cursorLocked { _ = CGAssociateMouseAndMouseCursorPosition(1); cursorLocked = false }
        if cursorHidden { NSCursor.unhide(); cursorHidden = false }
        let hadCapture = captureAttempted
        captureAttempted = false
        resetMotion()
        if hadCapture { onCaptureChanged?(false) }
    }
    deinit { endCapture() }
    private func drainScroll() {
        guard isControlling, hid.connected else { resetMotion(); return }
        let now = ProcessInfo.processInfo.systemUptime
        let idle = now-lastScrollTime
        if swipeActive {
            let dx = Int(max(-24,min(24,swipeX)).rounded(.towardZero))
            let dy = Int(max(-24,min(24,swipeY)).rounded(.towardZero))
            if (dx != 0 || dy != 0) && hid.tryScroll(dx:dx,dy:dy) {
                swipeX -= Double(dx); swipeY -= Double(dy)
            }
            if (gestureEnded && abs(swipeX) < 1 && abs(swipeY) < 1) || idle > 0.12 {
                finishSwipe()
            }
        } else if idle < 0.10, let step = wheel.next(at:now) {
            if hid.tryScroll(wheel:step) {
                wheel.accepted(step,at:now); scrollSentCount += 1
            } else { scrollBusyCount += 1 }
        }
        if idle >= 0.10 || (gestureEnded && !swipeActive && abs(wheel.pending) < 1) {
            wheel.discard()
            finishSwipe()
            scrollTimer?.invalidate(); scrollTimer = nil
        }
    }
    private func startScrollTimer() {
        guard scrollTimer == nil else { return }
        let t = Timer(timeInterval:1.0/60.0,repeats:true) { [weak self] _ in self?.drainScroll() }
        scrollTimer = t
        RunLoop.main.add(t,forMode:.common)
    }
    private static func whole(_ amount: Double, _ remainder: inout Double) -> Int {
        let total = amount + remainder
        let n = Int(total.rounded(.towardZero))
        remainder = total - Double(n)
        return n
    }
    var isFullScreenPad = false
    init(hid: HID) { self.hid = hid; super.init(frame: .zero); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { resetMotion(); focused = true; needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { endCapture(); focused = false; hid.release(); needsDisplay = true; return true }
    override func updateTrackingAreas() {
        if let tracking = tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect,.activeInKeyWindow,.mouseMoved,.mouseEnteredAndExited], owner: self, userInfo: nil)
        addTrackingArea(area); tracking = area
        super.updateTrackingAreas()
    }
    override func draw(_ dirtyRect: NSRect) {
        if phoneStyle {
            NSColor.black.setFill(); NSBezierPath(rect:dirtyRect).fill()
            if mirror?.layer.isHidden == false { return }
        }
        (focused ? NSColor.controlAccentColor.withAlphaComponent(0.12) : NSColor.controlBackgroundColor).setFill()
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 16, yRadius: 16)
        box.fill()
        (focused ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke(); box.lineWidth = 2; box.stroke()
        let text = focused ? "Control pad active" : "Click to activate control pad"
        let a: [NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize: 19,weight: .semibold),.foregroundColor:NSColor.labelColor]
        let s = (text as NSString).size(withAttributes: a)
        (text as NSString).draw(at: NSPoint(x:(bounds.width-s.width)/2,y:bounds.midY+8),withAttributes:a)
        let hint = isFullScreenPad
            ? "Move • Click • Scroll • Type   |   \(InputPreferences.exitName) to exit   |   ⌘ , Settings"
            : "Move • Click • Scroll • Type   |   \(InputPreferences.exitName) to release"
        let b: [NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize: 12),.foregroundColor:NSColor.secondaryLabelColor]
        let hs = (hint as NSString).size(withAttributes:b)
        (hint as NSString).draw(at:NSPoint(x:(bounds.width-hs.width)/2,y:bounds.midY-22),withAttributes:b)
    }
    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.control,.option,.shift,.command])
        if event.keyCode == 53 && mods == InputPreferences.exitFlags {
            hid.release()
            if let onExit = onExit { onExit() } else { window?.makeFirstResponder(nil) }
            return
        }
        if event.keyCode == 43 && mods == .command {
            hid.release(); onSettings?(); return
        }
        guard isControlling else { return }
        if InputPreferences.media && functionKey(event,down:true) { return }
        hid.flags(event); hid.key(event,down:true)
    }
    override func keyUp(with event: NSEvent) {
        guard isControlling else { return }
        if InputPreferences.media && functionKey(event,down:false) { return }
        hid.key(event,down:false)
    }
    private func functionKey(_ event:NSEvent, down:Bool) -> Bool {
        // Standard F-row fallback for keyboards that send ordinary F-key events.
        let map: [UInt16:UInt16] = [122:0x70,120:0x6F,118:0x221,96:0xCF,98:0xB6,100:0xCD,101:0xB5,109:0xE2,103:0xEA,111:0xE9]
        if event.keyCode == 99 {
            if down && !event.isARepeat { hid.chord(43,modifier:8) }; return true
        }
        guard let usage = map[event.keyCode] else { return false }
        if down { hid.consumerPulse(usage) }
        return true
    }
    func systemKey(_ event:NSEvent) -> Bool {
        guard isControlling, InputPreferences.media, event.subtype.rawValue == 8 else { return false }
        let key = (event.data1 >> 16) & 0xFFFF
        let state = (event.data1 >> 8) & 0xFF
        let usages: [Int:UInt16] = [0:0xE9,1:0xEA,2:0x6F,3:0x70,7:0xE2,16:0xCD,17:0xB5,18:0xB6,19:0xB3,20:0xB4]
        guard let usage = usages[key], state == 0xA || state == 0xB else { return false }
        if state == 0xA { hid.consumerPulse(usage) }
        return true
    }
    override func flagsChanged(with event: NSEvent) { if isControlling { hid.flags(event) } }
    private func motion(_ e:NSEvent) {
        guard isControlling, !swipeActive else { return }
        // Avoid incidental trackpad pointer reports competing with wheel reports.
        if scrollTimer != nil && !gestureEnded && ProcessInfo.processInfo.systemUptime-lastScrollTime < 0.05 && !hid.primaryButtonDown { return }
        let dx = Self.whole(Double(e.deltaX)*InputPreferences.mouse,&remainderX)
        let dy = Self.whole(Double(e.deltaY)*InputPreferences.mouse,&remainderY)
        if dx != 0 || dy != 0 { hid.pointer(dx:dx,dy:dy) }
    }
    override func mouseMoved(with e:NSEvent) { motion(e) }
    override func mouseExited(with e:NSEvent) {
        if !cursorLocked { endCapture(); hid.release(); window?.makeFirstResponder(nil) }
    }
    override func mouseDragged(with e:NSEvent) { motion(e) }
    override func rightMouseDragged(with e:NSEvent) { motion(e) }
    override func mouseDown(with e:NSEvent) {
        if !focused || !captureAttempted {
            window?.makeFirstResponder(self); beginCapture(); return
        }
        beginCapture()
        finishSwipe()
        hid.pointer(button:1,down:true)
    }
    override func mouseUp(with e:NSEvent) { if isControlling { hid.pointer(button:1,down:false) } }
    override func rightMouseDown(with e:NSEvent) { if isControlling { finishSwipe(); hid.pointer(button:2,down:true) } }
    override func rightMouseUp(with e:NSEvent) { if isControlling { hid.pointer(button:2,down:false) } }
    override func scrollWheel(with e:NSEvent) {
        guard isControlling, hid.connected else { return }
        if e.phase.contains(.cancelled) {
            resetMotion(); return
        }
        if e.phase.contains(.began) {
            finishSwipe(); wheel.beginGesture(); gestureEnded = false
        }
        let momentum = !e.momentumPhase.isEmpty
        if momentum && (!InputPreferences.momentum || InputPreferences.swipe) { return }
        let ended = e.phase.contains(.ended) || e.momentumPhase.contains(.ended)
        let direction = InputPreferences.natural ? 1.0 : -1.0
        let now = ProcessInfo.processInfo.systemUptime
        if e.hasPreciseScrollingDeltas && InputPreferences.swipe {
            // A drag is optional because it changes the iPhone pointer position
            // and can select content instead of scrolling, depending on the app.
            // Wait for real movement before pressing the button.
            guard swipeActive || !hid.primaryButtonDown else { return }
            swipeX += Double(e.scrollingDeltaX)*InputPreferences.scroll*5*direction
            swipeY -= Double(e.scrollingDeltaY)*InputPreferences.scroll*5*direction
            if !swipeActive && !ended && hypot(swipeX,swipeY) >= 6 {
                swipeActive = true
                hid.pointer(button:1,down:true)
            }
            swipeX = max(-36,min(36,swipeX)); swipeY = max(-36,min(36,swipeY))
            lastScrollTime = now; gestureEnded = ended
            if swipeActive {
                startScrollTimer(); drainScroll()
            } else if ended { finishSwipe() }
            return
        }
        // Treat macOS precise deltas as displacement, not HID counts.
        // Default speed: about 8 trackpad points per one wheel count.
        let delta = e.hasPreciseScrollingDeltas ? Double(e.scrollingDeltaY)*1.25 : Double(e.deltaY)*10
        let scaled = delta * InputPreferences.scroll * direction
        if scaled != 0 {
            scrollInputCount += 1
            wheel.add(scaled)
            lastScrollTime = now; gestureEnded = false
            startScrollTimer()
        }
        if ended { gestureEnded = true }
    }
}

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var hid: HID!
    var pad: Pad!
    private var immersiveWindow: ImmersiveWindow?
    private let mirror = ScreenMirror()
    private let connectButton = NSButton(title:"Connect iPhone",target:nil,action:nil)
    private let cancelButton = NSButton(title:"Cancel",target:nil,action:nil)
    private let mirrorStatus = NSTextField(wrappingLabelWithString:"")
    private let setupPanel = NSView()
    private let setupTitle = NSTextField(labelWithString:"iPhoneRemote")
    private let setupText = NSTextField(wrappingLabelWithString:"")
    private let connectionLabel = NSTextField(labelWithString:"")
    private let captureHint = PhoneHintView(labelWithString:"")
    private let phoneMenuButton = NSButton(title:"⋯",target:nil,action:nil)
    private let fullScreenButton = NSButton(title:"⛶",target:nil,action:nil)
    private var phoneRatio = PhoneGeometry.portraitRatio
    private var preferredShortSide: CGFloat = 300
    private var applyingPhoneSize = false
    private var useAirPlayPassword = true
    private var connecting = false
    private var padOnly = false
    private var hintGeneration = 0
    private var floating = false
    private var restartPending = false
    private var directConnect: Bool {
        get { UserDefaults.standard.bool(forKey:"directConnectExperimental") }
        set { UserDefaults.standard.set(newValue,forKey:"directConnectExperimental") }
    }
    private var allowUnauthenticated: Bool {
        get { UserDefaults.standard.bool(forKey:"allowUnauthenticatedAirPlay") }
        set { UserDefaults.standard.set(newValue,forKey:"allowUnauthenticatedAirPlay") }
    }
    private var eventMonitor: Any?
    private var statusItem: NSStatusItem?
    private let naturalBox = NSButton(checkboxWithTitle:"Follow Mac scroll direction",target:nil,action:nil)
    private let momentumBox = NSButton(checkboxWithTitle:"Forward inertial scrolling",target:nil,action:nil)
    private let swipeBox = NSButton(checkboxWithTitle:"Trackpad swipe / drag mode (experimental)",target:nil,action:nil)
    private let lockBox = NSButton(checkboxWithTitle:"Lock Mac cursor",target:nil,action:nil)
    private let hideBox = NSButton(checkboxWithTitle:"Hide Mac cursor",target:nil,action:nil)
    private let reconnectBox = NSButton(checkboxWithTitle:"Reconnect automatically",target:nil,action:nil)
    private let menuBox = NSButton(checkboxWithTitle:"Keep menu bar icon",target:nil,action:nil)
    private let mediaBox = NSButton(checkboxWithTitle:"Forward media / F-row actions",target:nil,action:nil)
    private let directConnectBox = NSButton(checkboxWithTitle:"Direct Connect (experimental, nearby devices)",target:nil,action:nil)
    private let openAirPlayBox = NSButton(checkboxWithTitle:"Allow AirPlay without a password (trusted networks only)",target:nil,action:nil)
    private let layoutPopup = NSPopUpButton(frame:.zero,pullsDown:false)
    private let shortcutPopup = NSPopUpButton(frame:.zero,pullsDown:false)
    private var savedPresentation: NSApplication.PresentationOptions?
    private var settingsWindow: NSWindow?
    private let mouseSlider = NSSlider(value:InputPreferences.defaultMouse,minValue:0.05,maxValue:2,target:nil,action:nil)
    private let scrollSlider = NSSlider(value:InputPreferences.defaultScroll,minValue:0.01,maxValue:2,target:nil,action:nil)
    private let mouseValue = NSTextField(labelWithString:"")
    private let scrollValue = NSTextField(labelWithString:"")
    let status = NSTextField(wrappingLabelWithString: "Bluetooth initializing…")
    func applicationDidFinishLaunching(_ notification: Notification) {
        InputPreferences.register()
        hid = HID()
        pad = Pad(hid:hid)
        pad.onSettings = { [weak self] in self?.showSettings() }
        let visible = NSScreen.main?.visibleFrame.height ?? 800
        let height = min(760,max(520,visible-48))
        let width = (height-PhoneGeometry.bezelHeight)*PhoneGeometry.portraitRatio+PhoneGeometry.bezelWidth
        preferredShortSide = width-PhoneGeometry.bezelWidth
        window = ImmersiveWindow(contentRect:NSRect(x:0,y:0,width:width,height:height),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.title = "iPhoneRemote"
        window.minSize = NSSize(width:200,height:200)
        window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = true
        window.level = .normal
        window.delegate = self
        window.collectionBehavior = [.fullScreenNone]
        let root = NSView(); root.wantsLayer = true
        root.appearance = NSAppearance(named:.darkAqua)
        root.layer?.backgroundColor = NSColor(calibratedWhite:0.065,alpha:1).cgColor
        root.layer?.cornerRadius = 36; root.layer?.masksToBounds = true
        root.layer?.borderWidth = 1.5; root.layer?.borderColor = NSColor(calibratedWhite:0.28,alpha:1).cgColor
        window.contentView = root
        let strip = PhoneDragStrip(); strip.translatesAutoresizingMaskIntoConstraints = false
        let caption = NSTextField(labelWithString:"iPhoneRemote")
        caption.font = .systemFont(ofSize:11,weight:.medium); caption.textColor = .secondaryLabelColor
        phoneMenuButton.target = self; phoneMenuButton.action = #selector(showPhoneMenu(_:))
        phoneMenuButton.isBordered = false; phoneMenuButton.font = .systemFont(ofSize:19,weight:.bold)
        phoneMenuButton.toolTip = "Phone menu"
        fullScreenButton.target = self; fullScreenButton.action = #selector(togglePadFullScreen)
        fullScreenButton.isBordered = false; fullScreenButton.font = .systemFont(ofSize:16,weight:.medium)
        fullScreenButton.toolTip = "Full screen"
        if let image = NSImage(systemSymbolName:"arrow.up.left.and.arrow.down.right",accessibilityDescription:"Full screen") {
            fullScreenButton.image = image; fullScreenButton.imagePosition = .imageOnly
        }
        for view in [caption,fullScreenButton,phoneMenuButton] { view.translatesAutoresizingMaskIntoConstraints = false; strip.addSubview(view) }
        // The screen is the entire input surface, with a rounded clipping mask.
        pad.phoneStyle = true; pad.translatesAutoresizingMaskIntoConstraints = false
        pad.layer?.cornerRadius = 28; pad.layer?.masksToBounds = true
        pad.mirror = mirror; mirror.attach(to:pad)
        pad.onCaptureChanged = { [weak self] captured in
            if captured { self?.hideCaptureHint() } else { self?.showCaptureHint() }
        }
        setupPanel.wantsLayer = true; setupPanel.translatesAutoresizingMaskIntoConstraints = false
        setupPanel.layer?.backgroundColor = NSColor(calibratedWhite:0.095,alpha:1).cgColor
        setupPanel.layer?.cornerRadius = 28; setupPanel.layer?.masksToBounds = true
        let phoneIcon = NSImageView()
        phoneIcon.image = NSImage(systemSymbolName:"iphone",accessibilityDescription:"iPhone")
        phoneIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize:52,weight:.light)
        phoneIcon.contentTintColor = .controlAccentColor
        setupTitle.font = .systemFont(ofSize:25,weight:.bold); setupTitle.alignment = .center
        setupText.font = .systemFont(ofSize:13); setupText.alignment = .center
        setupText.textColor = .secondaryLabelColor; setupText.maximumNumberOfLines = 8
        connectionLabel.font = .systemFont(ofSize:11,weight:.medium); connectionLabel.alignment = .center
        connectionLabel.textColor = .secondaryLabelColor
        mirrorStatus.font = .monospacedSystemFont(ofSize:12,weight:.medium)
        mirrorStatus.alignment = .center; mirrorStatus.maximumNumberOfLines = 8
        mirrorStatus.isSelectable = true; mirrorStatus.textColor = .labelColor
        connectButton.target = self; connectButton.action = #selector(connectPhone)
        connectButton.bezelStyle = .rounded; connectButton.controlSize = .large
        connectButton.font = .systemFont(ofSize:15,weight:.semibold)
        cancelButton.target = self; cancelButton.action = #selector(disconnectPhone)
        cancelButton.isBordered = false; cancelButton.contentTintColor = .secondaryLabelColor
        let stack = NSStackView(views:[phoneIcon,setupTitle,setupText,mirrorStatus,connectButton,cancelButton,connectionLabel])
        stack.orientation = .vertical; stack.alignment = .centerX; stack.spacing = 15
        stack.translatesAutoresizingMaskIntoConstraints = false
        setupPanel.addSubview(stack)
        captureHint.translatesAutoresizingMaskIntoConstraints = false
        captureHint.font = .systemFont(ofSize:12,weight:.medium); captureHint.alignment = .center
        captureHint.textColor = .white; captureHint.drawsBackground = true
        captureHint.backgroundColor = NSColor(calibratedWhite:0.05,alpha:0.82)
        captureHint.wantsLayer = true; captureHint.layer?.cornerRadius = 9; captureHint.layer?.masksToBounds = true
        captureHint.isHidden = true
        root.addSubview(strip)
        root.addSubview(pad)
        root.addSubview(setupPanel)
        root.addSubview(captureHint)
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo:root.topAnchor,constant:3),
            strip.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:14),
            strip.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-14),
            strip.heightAnchor.constraint(equalToConstant:25),
            caption.centerXAnchor.constraint(equalTo:strip.centerXAnchor), caption.centerYAnchor.constraint(equalTo:strip.centerYAnchor),
            phoneMenuButton.trailingAnchor.constraint(equalTo:strip.trailingAnchor), phoneMenuButton.centerYAnchor.constraint(equalTo:strip.centerYAnchor),
            phoneMenuButton.widthAnchor.constraint(equalToConstant:28),
            fullScreenButton.trailingAnchor.constraint(equalTo:phoneMenuButton.leadingAnchor,constant:-3),
            fullScreenButton.centerYAnchor.constraint(equalTo:strip.centerYAnchor), fullScreenButton.widthAnchor.constraint(equalToConstant:25),
            caption.trailingAnchor.constraint(lessThanOrEqualTo:fullScreenButton.leadingAnchor,constant:-3),
            pad.topAnchor.constraint(equalTo:strip.bottomAnchor,constant:2),
            pad.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:8), pad.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-8),
            pad.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-8),
            setupPanel.topAnchor.constraint(equalTo:pad.topAnchor), setupPanel.bottomAnchor.constraint(equalTo:pad.bottomAnchor),
            setupPanel.leadingAnchor.constraint(equalTo:pad.leadingAnchor), setupPanel.trailingAnchor.constraint(equalTo:pad.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo:setupPanel.centerYAnchor), stack.leadingAnchor.constraint(equalTo:setupPanel.leadingAnchor,constant:22),
            stack.trailingAnchor.constraint(equalTo:setupPanel.trailingAnchor,constant:-22),
            setupText.widthAnchor.constraint(equalTo:stack.widthAnchor),
            mirrorStatus.widthAnchor.constraint(equalTo:stack.widthAnchor),
            connectButton.widthAnchor.constraint(equalTo:stack.widthAnchor),
            captureHint.centerXAnchor.constraint(equalTo:pad.centerXAnchor),
            captureHint.bottomAnchor.constraint(equalTo:pad.bottomAnchor,constant:-22),
            captureHint.widthAnchor.constraint(lessThanOrEqualTo:pad.widthAnchor,constant:-18),
            captureHint.heightAnchor.constraint(equalToConstant:28)
        ])
        mirror.videoSizeChanged = { [weak self] dimensions in self?.updatePhoneAspect(dimensions) }
        mirror.status = { [weak self] message in
            guard let self = self else { return }
            self.mirrorStatus.stringValue = message
            if !self.mirror.running {
                self.connecting = false
                if self.restartPending {
                    self.restartPending = false
                    self.connectPhone()
                    return
                }
            }
            self.refreshPhone()
            if !self.mirror.layer.isHidden { self.showCaptureHint() }
        }
        hid.status = { [weak self] text in
            NSLog("iPhoneRemote Bluetooth: %@",text)
            self?.status.stringValue = text
            self?.refreshPhone()
        }
        refreshPhone()
        let menu = NSMenu(); let item = NSMenuItem(); menu.addItem(item)
        let appMenu = NSMenu()
        let settingsItem = NSMenuItem(title:"Settings…",action:#selector(showSettings),keyEquivalent:",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        let minimize = NSMenuItem(title:"Minimize",action:#selector(minimizePhone),keyEquivalent:"m")
        minimize.target = self; appMenu.addItem(minimize)
        appMenu.addItem(withTitle:"Quit iPhoneRemote",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        item.submenu = appMenu
        NSApp.mainMenu = menu
        window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching:.systemDefined) { [weak self] event in
            guard let self = self else { return event }
            let current: Pad? = (self.immersiveWindow?.contentView as? Pad) ?? self.pad
            return current?.systemKey(event) == true ? nil : event
        }
        hid.connectionChanged = { [weak self] in self?.refreshMenuBar(); self?.refreshPhone() }
        refreshMenuBar()
        if InputPreferences.autoReconnect && UserDefaults.standard.string(forKey:"pairedCentral") != nil { hid.start(manual:false) }
    }
    private var phoneAvailable: NSRect {
        (window.screen ?? NSScreen.main)?.visibleFrame.insetBy(dx:8,dy:8) ?? NSRect(x:0,y:0,width:1200,height:800)
    }
    private func contentSize(for frameSize:NSSize) -> NSSize {
        window.contentRect(forFrameRect:NSRect(origin:.zero,size:frameSize)).size
    }
    private func frameSize(for contentSize:NSSize) -> NSSize {
        window.frameRect(forContentRect:NSRect(origin:.zero,size:contentSize)).size
    }
    private var phoneMinimum: CGFloat { mirror.videoSize == nil && !padOnly ? 245 : 145 }
    private func updatePhoneAspect(_ dimensions:CGSize?) {
        guard window != nil else { return }
        let newRatio = dimensions.map { max(0.25,min(4,$0.width/$0.height)) } ?? PhoneGeometry.portraitRatio
        // Ignore tiny encoder aperture differences; orientation comes from the actual video.
        guard abs(newRatio-phoneRatio) > 0.005 else { return }
        phoneRatio = newRatio
        let available = phoneAvailable
        let content = PhoneGeometry.size(shortSide:preferredShortSide,ratio:phoneRatio,available:contentSize(for:available.size),minimum:phoneMinimum)
        let size = frameSize(for:content)
        let old = window.frame
        let x = min(max(old.midX-size.width/2,available.minX),max(available.minX,available.maxX-size.width))
        let y = min(max(old.midY-size.height/2,available.minY),max(available.minY,available.maxY-size.height))
        applyingPhoneSize = true
        window.setFrame(NSRect(origin:NSPoint(x:x,y:y),size:size),display:true)
        applyingPhoneSize = false
    }
    func windowWillResize(_ sender:NSWindow,to proposedFrame:NSSize) -> NSSize {
        guard sender === window, !applyingPhoneSize else { return proposedFrame }
        if pad.isControlling { pad.endCapture(); window.makeFirstResponder(nil); hid.release() }
        let short = PhoneGeometry.proposedShortSide(contentSize(for:proposedFrame),from:contentSize(for:sender.frame.size),ratio:phoneRatio)
        let content = PhoneGeometry.size(shortSide:short,ratio:phoneRatio,available:contentSize(for:phoneAvailable.size),minimum:phoneMinimum)
        return frameSize(for:content)
    }
    func windowDidResize(_ notification:Notification) {
        guard let resized = notification.object as? NSWindow,resized === window,!applyingPhoneSize else { return }
        preferredShortSide = PhoneGeometry.shortSide(for:contentSize(for:resized.frame.size),ratio:phoneRatio)
    }
    private func refreshPhone() {
        guard window != nil else { return }
        let live = !mirror.layer.isHidden
        fullScreenButton.isEnabled = live || padOnly
        if !live && !padOnly && immersiveWindow != nil { exitImmersive() }
        setupPanel.isHidden = live || padOnly
        connectionLabel.stringValue = (hid.connected ? "Bluetooth connected" : "Bluetooth not connected") + (mirror.running ? "  ·  AirPlay on" : "")
        if !setupPanel.isHidden {
            setupTitle.stringValue = connecting ? "Connect your iPhone" : "iPhoneRemote"
            setupText.stringValue = connecting
                ? (hid.connected ? "Open Control Center on your iPhone. Tap Screen Mirroring and choose the receiver shown below." : "Pair your iPhone in Bluetooth settings with AssistiveTouch enabled. Then open Control Center → Screen Mirroring and select the receiver shown below.")
                : "Your iPhone, right on your Mac."
            connectButton.title = connecting ? "Connecting…" : "Connect iPhone"
            connectButton.isEnabled = !connecting
            cancelButton.isHidden = !connecting
        } else if live && !hid.connected {
            pad.endCapture(); window.makeFirstResponder(nil)
            showCaptureHint()
        }
        if !live && !padOnly { pad.endCapture(); window.makeFirstResponder(nil); hideCaptureHint() }
    }
    private func hideCaptureHint() {
        hintGeneration += 1; captureHint.isHidden = true
    }
    private func showCaptureHint() {
        guard window != nil, !mirror.layer.isHidden || padOnly, !pad.isControlling else { return }
        hintGeneration += 1
        let token = hintGeneration
        captureHint.stringValue = hid.connected ? "  Click to control  ·  \(InputPreferences.exitName) to release  " : "  Pair Bluetooth to control your iPhone  "
        captureHint.isHidden = false
        if hid.connected {
            DispatchQueue.main.asyncAfter(deadline:.now()+3.5) { [weak self] in
                guard let self = self, self.hintGeneration == token else { return }
                self.captureHint.isHidden = true
            }
        }
    }
    @objc func connectPhone() {
        guard !connecting else { return }
        padOnly = false; connecting = true
        mirrorStatus.stringValue = "Starting connection…"
        if !hid.connected { hid.start() }
        if !mirror.running { toggleMirroring() }
        if !mirror.running { connecting = false }
        refreshPhone()
    }
    @objc func disconnectPhone() {
        restartPending = false
        connecting = false; padOnly = false
        window.makeFirstResponder(nil); pad.endCapture(); hid.release()
        if mirror.running { mirror.stop() }
        else { mirrorStatus.stringValue = "" }
        refreshPhone()
    }
    @objc func switchAirPlayAuthentication() {
        guard !mirror.running else {
            let alert = NSAlert()
            alert.messageText = "Stop mirroring first"
            alert.informativeText = "Stop the current receiver before switching authentication methods."
            alert.runModal()
            return
        }
        useAirPlayPassword.toggle()
        connecting = false
        mirrorStatus.stringValue = useAirPlayPassword ? "Password mode selected." : "PIN pairing mode selected."
        refreshPhone()
    }
    @objc func showPadOnly() {
        padOnly = true; connecting = false; refreshPhone()
        if !hid.connected { hid.start() }
        showCaptureHint()
    }
    @objc func closePhone() { window.close() }
    @objc func minimizePhone() {
        exitImmersive(); pad.endCapture(); window.makeFirstResponder(nil); hid.release()
        window.miniaturize(nil)
    }
    func windowWillMiniaturize(_ notification:Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        pad.endCapture(); window.makeFirstResponder(nil); hid.release()
    }
    @objc func toggleFloating() {
        floating.toggle(); window.level = floating ? .floating : .normal
    }
    @objc func showPhoneMenu(_ sender:NSButton) {
        window.makeFirstResponder(nil); pad.endCapture()
        let menu = NSMenu()
        func add(_ title:String,_ action:Selector) {
            let item = NSMenuItem(title:title,action:action,keyEquivalent:""); item.target = self; menu.addItem(item)
        }
        if mirror.running { add("Stop mirroring",#selector(disconnectPhone)); add("Restart mirroring",#selector(restartMirroring)) }
        else { add("Connect iPhone",#selector(connectPhone)) }
        if !directConnect && !allowUnauthenticated { add(useAirPlayPassword ? "Use PIN pairing instead" : "Use password authentication instead",#selector(switchAirPlayAuthentication)) }
        let directItem = NSMenuItem(title:"Direct Connect (experimental)",action:#selector(toggleDirectConnectFromMenu),keyEquivalent:"")
        directItem.target = self; directItem.state = directConnect ? .on : .off; menu.addItem(directItem)
        add("Pair Bluetooth",#selector(startPairing))
        if padOnly && mirror.layer.isHidden { add("Return to setup",#selector(disconnectPhone)) }
        else { add("Control without mirroring",#selector(showPadOnly)) }
        let qualityItem = NSMenuItem(title:"Video quality",action:nil,keyEquivalent:"")
        let qualityMenu = NSMenu()
        for profile in MirrorQuality.allCases {
            let item = NSMenuItem(title:profile.title,action:#selector(selectMirrorQuality(_:)),keyEquivalent:"")
            item.target = self; item.tag = profile.rawValue
            item.state = profile == MirrorQuality.selected ? .on : .off
            qualityMenu.addItem(item)
        }
        qualityItem.submenu = qualityMenu; menu.addItem(qualityItem)
        add("Video performance",#selector(showMirrorPerformance))
        let audioItem = NSMenuItem(title:"Play iPhone audio on Mac",action:#selector(toggleMirrorAudio),keyEquivalent:"")
        audioItem.target = self; audioItem.state = MirrorAudio.enabled ? .on : .off
        menu.addItem(audioItem)
        add("Full screen",#selector(togglePadFullScreen))
        add(floating ? "Disable always on top" : "Keep above other windows",#selector(toggleFloating))
        menu.addItem(.separator())
        let quick = NSMenuItem(title:"Quick Actions",action:nil,keyEquivalent:""); quick.submenu = actionMenu(); menu.addItem(quick)
        add("Type Clipboard",#selector(typeClipboard)); add("Input Status",#selector(showInputStatus))
        add("Settings…",#selector(showSettings)); add("Minimize",#selector(minimizePhone)); add("Close",#selector(closePhone))
        menu.popUp(positioning:nil,at:NSPoint(x:0,y:sender.bounds.minY),in:sender)
    }
    @objc func selectMirrorQuality(_ sender:NSMenuItem) {
        guard let profile = MirrorQuality(rawValue:sender.tag), profile != MirrorQuality.selected else { return }
        UserDefaults.standard.set(profile.rawValue,forKey:"mirrorQuality")
        let alert = NSAlert()
        alert.messageText = profile.title
        alert.informativeText = (mirror.running ? "Restart the receiver to apply this quality setting, then select it again on your iPhone. Bluetooth stays connected. " : "This setting applies to the next connection. ") + "The iPhone determines the actual resolution and frame rate."
        if mirror.running {
            alert.addButton(withTitle:"Restart Mirroring"); alert.addButton(withTitle:"Later")
            if alert.runModal() == .alertFirstButtonReturn { restartMirroring() }
        } else { alert.addButton(withTitle:"OK"); alert.runModal() }
    }
    @objc func restartMirroring() {
        guard !restartPending else { return }
        if !mirror.running { connectPhone(); return }
        restartPending = true; connecting = true
        window.makeFirstResponder(nil); pad.endCapture(); hid.release()
        mirror.stop(message:"Restarting AirPlay receiver…")
        refreshPhone()
    }
    @objc func toggleMirrorAudio() {
        let enabled = !MirrorAudio.enabled
        UserDefaults.standard.set(enabled,forKey:"mirrorAudio")
        let alert = NSAlert()
        alert.messageText = enabled ? "iPhone audio enabled" : "iPhone audio disabled"
        alert.informativeText = (mirror.running ? "Stop mirroring and reconnect to apply this change. " : "This setting applies to the next connection. ") + (enabled ? "Use your iPhone’s AirPlay volume and your Mac’s normal output volume to adjust playback." : "Mirroring will use the video-only receiver.")
        alert.addButton(withTitle:"OK"); alert.runModal()
    }
    @objc func showMirrorPerformance() {
        let alert = NSAlert()
        alert.messageText = "Video performance"
        alert.informativeText = mirror.performanceSummary
        alert.addButton(withTitle:"OK"); alert.runModal()
    }
    @objc func togglePadFullScreen() {
        if immersiveWindow != nil { exitImmersive(); return }
        guard (!mirror.layer.isHidden || padOnly), let screen = window.screen ?? NSScreen.main else { return }
        window.makeFirstResponder(nil); hid.release()
        let full = ImmersiveWindow(contentRect:screen.frame,styleMask:[.borderless],backing:.buffered,defer:false,screen:screen)
        full.isReleasedWhenClosed = false
        full.setFrame(screen.frame,display:true)
        full.collectionBehavior = [.moveToActiveSpace]
        full.backgroundColor = .black
        full.level = .floating
        full.acceptsMouseMovedEvents = true
        full.delegate = self
        let largePad = Pad(hid:hid)
        largePad.isFullScreenPad = true
        largePad.onExit = { [weak self] in self?.exitImmersive() }
        largePad.onSettings = { [weak self] in self?.showSettings() }
        largePad.mirror = mirror
        full.contentView = largePad
        mirror.attach(to:largePad)
        immersiveWindow = full
        savedPresentation = NSApp.presentationOptions
        NSApp.presentationOptions = [.hideDock,.hideMenuBar]
        full.makeKeyAndOrderFront(nil)
        window.orderOut(nil)
        full.makeFirstResponder(largePad)
        largePad.beginCapture()
    }
    private func exitImmersive(restoreMain:Bool = true) {
        guard let full = immersiveWindow else { return }
        immersiveWindow = nil
        (full.contentView as? Pad)?.endCapture()
        full.makeFirstResponder(nil); hid.release()
        NSApp.presentationOptions = savedPresentation ?? []
        savedPresentation = nil
        mirror.attach(to:pad)
        full.orderOut(nil); full.close()
        if restoreMain { window.makeKeyAndOrderFront(nil); window.makeFirstResponder(nil); refreshPhone() }
        else { window.orderFront(nil) }
    }
    @objc func toggleMirroring() {
        if mirror.running { mirror.stop(); return }
        window.makeFirstResponder(nil); hid.release()
        let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/uxplay")
        guard FileManager.default.isExecutableFile(atPath:executable.path) else {
            mirrorStatus.stringValue = "Screen receiver missing from this build. Please download the complete app ZIP."
            connecting = false; refreshPhone(); return
        }
        mirror.start(executable:executable,usePassword:useAirPlayPassword,allowUnauthenticated:allowUnauthenticated,direct:directConnect)
        refreshPhone()
    }
    @objc func showSettings() {
        exitImmersive()
        window.makeFirstResponder(nil); hid.release()
        if let settings = settingsWindow {
            refreshSettings(); settings.makeKeyAndOrderFront(nil); return
        }
        let settings = NSWindow(contentRect:NSRect(x:0,y:0,width:490,height:705),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        settings.title = "iPhoneRemote Settings"; settings.isReleasedWhenClosed = false
        let root = NSView(); settings.contentView = root
        let heading = NSTextField(labelWithString:"Control Pad")
        heading.font = .systemFont(ofSize:21,weight:.semibold)
        let description = NSTextField(wrappingLabelWithString:"Trackpad wheel reports use a paced, low-count stream. To route physical media keys without Accessibility permission, use Fn/Globe + F1–F12 or enable standard function keys in macOS Keyboard Shortcuts.")
        description.textColor = .secondaryLabelColor
        mouseSlider.target = self; mouseSlider.action = #selector(saveSettings); mouseSlider.isContinuous = true
        scrollSlider.target = self; scrollSlider.action = #selector(saveSettings); scrollSlider.isContinuous = true
        mouseValue.alignment = .right; scrollValue.alignment = .right
        let mouseLabel = NSTextField(labelWithString:"Mouse sensitivity")
        let scrollLabel = NSTextField(labelWithString:"Scrolling speed")
        let mouseRow = NSStackView(views:[mouseLabel,mouseSlider,mouseValue])
        let scrollRow = NSStackView(views:[scrollLabel,scrollSlider,scrollValue])
        for row in [mouseRow,scrollRow] { row.orientation = .horizontal; row.spacing = 12; row.alignment = .centerY }
        for label in [mouseLabel,scrollLabel] { label.widthAnchor.constraint(equalToConstant:115).isActive = true }
        for label in [mouseValue,scrollValue] { label.widthAnchor.constraint(equalToConstant:50).isActive = true }
        let reset = NSButton(title:"Restore Defaults",target:self,action:#selector(resetSettings))
        let done = NSButton(title:"Done",target:self,action:#selector(closeSettings))
        done.keyEquivalent = "\r"
        let buttons = NSStackView(views:[reset,done]); buttons.orientation = .horizontal; buttons.spacing = 8
        let checks = [naturalBox,momentumBox,swipeBox,lockBox,hideBox,reconnectBox,menuBox,mediaBox]
        for check in checks { check.target = self; check.action = #selector(saveSettings) }
        openAirPlayBox.target = self; openAirPlayBox.action = #selector(toggleOpenAirPlay)
        directConnectBox.target = self; directConnectBox.action = #selector(toggleDirectConnectFromSettings)
        layoutPopup.addItems(withTitles:["US ANSI","UK","German QWERTZ","French AZERTY"])
        shortcutPopup.addItems(withTitles:["Option + Escape","Control + Option + Escape","Shift + Option + Escape"])
        for popup in [layoutPopup,shortcutPopup] { popup.target = self; popup.action = #selector(saveSettings) }
        let layoutRow = NSStackView(views:[NSTextField(labelWithString:"iPhone keyboard layout (clipboard)"),layoutPopup])
        let shortcutRow = NSStackView(views:[NSTextField(labelWithString:"Exit shortcut"),shortcutPopup])
        for row in [layoutRow,shortcutRow] { row.orientation = .horizontal; row.spacing = 12; row.alignment = .centerY }
        let stack = NSStackView(views:[heading,description,mouseRow,scrollRow]+checks+[directConnectBox,openAirPlayBox,layoutRow,shortcutRow,buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:22),
            stack.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-22),
            stack.topAnchor.constraint(equalTo:root.topAnchor,constant:22),
            description.widthAnchor.constraint(equalTo:stack.widthAnchor),
            mouseRow.widthAnchor.constraint(equalTo:stack.widthAnchor),
            scrollRow.widthAnchor.constraint(equalTo:stack.widthAnchor)
        ])
        settingsWindow = settings
        refreshSettings(); settings.center(); settings.makeKeyAndOrderFront(nil)
    }
    @objc func toggleDirectConnectFromMenu() { setDirectConnect(!directConnect) }
    @objc func toggleDirectConnectFromSettings() { setDirectConnect(directConnectBox.state == .on) }
    private func setDirectConnect(_ enabled:Bool) {
        if enabled {
            let alert = NSAlert()
            alert.messageText = "Enable experimental Direct Connect?"
            alert.informativeText = "For nearby iPhones on a different network or without a router. Keep Wi-Fi and Bluetooth enabled on both devices. Enable AirPlay Receiver in macOS System Settings > General > AirDrop & Continuity. Direct Connect requires first-time PIN pairing even when password-free standard AirPlay is selected. Select iPhoneRemote Direct, not your Mac’s built-in receiver. This mode is experimental."
            alert.addButton(withTitle:"Enable Direct Connect"); alert.addButton(withTitle:"Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { refreshDirectConnectControls(); return }
        }
        directConnect = enabled
        refreshDirectConnectControls()
        if mirror.running {
            let alert = NSAlert()
            alert.messageText = "Apply connection mode?"
            alert.informativeText = "Restart mirroring to apply the new connection mode. Bluetooth remains connected."
            alert.addButton(withTitle:"Restart Mirroring"); alert.addButton(withTitle:"Later")
            if alert.runModal() == .alertFirstButtonReturn { restartMirroring() }
        }
    }
    private func refreshDirectConnectControls() {
        directConnectBox.state = directConnect ? .on : .off
        openAirPlayBox.state = allowUnauthenticated ? .on : .off
        openAirPlayBox.isEnabled = !directConnect
        openAirPlayBox.toolTip = directConnect ? "Direct Connect requires PIN pairing. Your saved standard AirPlay preference is unchanged." : nil
    }
    @objc func toggleOpenAirPlay() {
        if openAirPlayBox.state == .on {
            let alert = NSAlert()
            alert.messageText = "Allow password-free AirPlay?"
            alert.informativeText = "Anyone on the same reachable network may be able to connect to this receiver. Only enable on a private, trusted network. This setting is saved across app launches until you turn it off."
            alert.addButton(withTitle:"Cancel"); alert.addButton(withTitle:"Allow Password-Free AirPlay")
            guard alert.runModal() == .alertSecondButtonReturn else { refreshSettings(); return }
            allowUnauthenticated = true
        } else { allowUnauthenticated = false }
        refreshSettings()
        if mirror.running {
            let alert = NSAlert(); alert.messageText = "Apply AirPlay access setting?"
            alert.informativeText = "Restart the receiver to apply the change. Select the receiver again on your iPhone."
            alert.addButton(withTitle:"Restart Mirroring"); alert.addButton(withTitle:"Later")
            if alert.runModal() == .alertFirstButtonReturn { restartMirroring() }
        }
    }
    private func refreshSettings() {
        refreshDirectConnectControls()
        mouseSlider.doubleValue = InputPreferences.mouse
        scrollSlider.doubleValue = InputPreferences.scroll
        mouseValue.stringValue = "\(Int((mouseSlider.doubleValue * 100).rounded()))%"
        scrollValue.stringValue = "\(Int((scrollSlider.doubleValue * 100).rounded()))%"
        for (box,value) in [(naturalBox,InputPreferences.natural),(momentumBox,InputPreferences.momentum),(swipeBox,InputPreferences.swipe),(lockBox,InputPreferences.lock),(hideBox,InputPreferences.hide),(reconnectBox,InputPreferences.autoReconnect),(menuBox,InputPreferences.menuBar),(mediaBox,InputPreferences.media)] { box.state = value ? .on : .off }
        layoutPopup.selectItem(at:max(0,min(3,InputPreferences.layout)))
        shortcutPopup.selectItem(at:max(0,min(2,InputPreferences.shortcut)))
    }
    @objc func saveSettings() {
        UserDefaults.standard.set(mouseSlider.doubleValue,forKey:InputPreferences.mouseKey)
        UserDefaults.standard.set(scrollSlider.doubleValue,forKey:InputPreferences.scrollKey)
        for (box,key) in [(naturalBox,"naturalScroll"),(momentumBox,"scrollMomentum"),(swipeBox,"trackpadSwipe"),(lockBox,"cursorLock"),(hideBox,"hideCursor"),(reconnectBox,"autoReconnect"),(menuBox,"menuBarMode"),(mediaBox,"mediaFunctionKeys")] { UserDefaults.standard.set(box.state == .on,forKey:key) }
        UserDefaults.standard.set(layoutPopup.indexOfSelectedItem,forKey:"keyboardLayout")
        UserDefaults.standard.set(shortcutPopup.indexOfSelectedItem,forKey:"exitShortcut")
        refreshSettings(); refreshMenuBar(); pad.needsDisplay = true
    }
    @objc func resetSettings() {
        UserDefaults.standard.removeObject(forKey:"allowUnauthenticatedAirPlay")
        UserDefaults.standard.removeObject(forKey:"directConnectExperimental")
        UserDefaults.standard.set(InputPreferences.defaultMouse,forKey:InputPreferences.mouseKey)
        UserDefaults.standard.set(InputPreferences.defaultScroll,forKey:InputPreferences.scrollKey)
        for key in ["naturalScroll","scrollMomentum","trackpadSwipe","cursorLock","hideCursor","autoReconnect","menuBarMode","mediaFunctionKeys","keyboardLayout","exitShortcut"] { UserDefaults.standard.removeObject(forKey:key) }
        refreshSettings(); refreshMenuBar(); pad.needsDisplay = true
    }
    @objc func closeSettings() {
        settingsWindow?.orderOut(nil); window.makeKeyAndOrderFront(nil)
    }
    func applicationDidResignActive(_ notification:Notification) {
        pad.endCapture(); window.makeFirstResponder(nil)
        exitImmersive(restoreMain:false); hid.release()
    }
    @objc func showInputStatus() {
        let alert = NSAlert()
        alert.messageText = "Bluetooth input diagnostics"
        alert.informativeText = hid.inputStatus + "\n" + pad.scrollDiagnostic + "\n\nIf Media is not subscribed, forget the old Bluetooth device on iPhone, quit both old and new app copies, launch this build, and pair again.\n\nIf the physical keys still control your Mac, enable standard function keys in Mac System Settings > Keyboard > Keyboard Shortcuts > Function Keys, or hold Fn/Globe while pressing the key. Test Volume Up in Quick Actions first."
        alert.runModal()
    }
    @objc func showMain() { NSApp.activate(ignoringOtherApps:true); if window.isMiniaturized { window.deminiaturize(nil) }; window.makeKeyAndOrderFront(nil) }
    private func actionMenu() -> NSMenu {
        let menu = NSMenu()
        for (title,tag) in [("Home",0x40),("Spotlight",0x221),("App Switcher (⌘ Tab)",-1),("Lock iPhone",0x30),("Show / Hide On-screen Keyboard",0x1AE),("Globe / Change Layout",0x29D),("Brightness Up",0x6F),("Brightness Down",0x70),("Volume Up",0xE9),("Volume Down",0xEA),("Mute",0xE2),("Play / Pause",0xCD),("Previous Track",0xB6),("Next Track",0xB5)] {
            let item = NSMenuItem(title:title,action:#selector(quickAction(_:)),keyEquivalent:"")
            item.target = self; item.tag = tag; menu.addItem(item)
        }
        return menu
    }
    @objc func showActions(_ sender:NSButton) {
        window.makeFirstResponder(nil)
        actionMenu().popUp(positioning:nil,at:NSPoint(x:0,y:sender.bounds.height),in:sender)
    }
    @objc func quickAction(_ sender:NSMenuItem) {
        guard hid.connected else { status.stringValue = "Pair your iPhone before sending quick actions."; return }
        if sender.tag == -1 { hid.chord(43,modifier:8) }
        else { hid.consumerPulse(UInt16(sender.tag)) }
    }
    private func refreshMenuBar() {
        if !InputPreferences.menuBar {
            if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }; statusItem = nil; return
        }
        if statusItem == nil { statusItem = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength) }
        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName:hid.connected ? "iphone.radiowaves.left.and.right" : "iphone",accessibilityDescription:"iPhoneRemote")
            button.image?.isTemplate = true
            button.toolTip = hid.connected ? "iPhoneRemote — connected" : "iPhoneRemote — disconnected"
        }
        let menu = NSMenu()
        func add(_ title:String,_ selector:Selector) {
            let item = NSMenuItem(title:title,action:selector,keyEquivalent:""); item.target = self; menu.addItem(item)
        }
        add(hid.connected ? "Connected" : "Show iPhoneRemote",#selector(showMain))
        add("Open phone window",#selector(showMain))
        add("Connect iPhone",#selector(connectPhone)); add("Stop mirroring",#selector(disconnectPhone))
        add("Start pairing",#selector(startPairing)); add("Stop Bluetooth",#selector(stopPairing))
        add("Settings…",#selector(showSettings))
        let quick = NSMenuItem(title:"Quick Actions",action:nil,keyEquivalent:""); quick.submenu = actionMenu(); menu.addItem(quick)
        menu.addItem(.separator())
        let quit = NSMenuItem(title:"Quit",action:#selector(NSApplication.terminate(_:)),keyEquivalent:""); quit.target = NSApp; menu.addItem(quit)
        statusItem?.menu = menu
    }
    @objc func typeClipboard() {
        guard hid.connected else { status.stringValue = "Pair your iPhone before typing."; return }
        guard let value = NSPasteboard.general.string(forType:.string), !value.isEmpty else { status.stringValue = "The clipboard contains no plain text."; return }
        let text = String(value.prefix(2000))
        let strokes = ClipboardKeys.encode(text,layout:InputPreferences.layout)
        guard !strokes.isEmpty else { status.stringValue = "No clipboard characters can be typed in the chosen layout."; return }
        let skipped = text.count-strokes.count
        let alert = NSAlert()
        alert.messageText = "Type clipboard into your iPhone?"
        alert.informativeText = "Will send \(strokes.count) supported characters to the focused field on your iPhone. Unsupported characters skipped: \(skipped). Maximum 2,000 characters. Make sure the destination is correct."
        alert.addButton(withTitle:"Type"); alert.addButton(withTitle:"Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            window.makeKeyAndOrderFront(nil)
            if !setupPanel.isHidden { padOnly = true; refreshPhone() }
            window.makeFirstResponder(pad)
            hid.typeText(strokes)
        }
    }
    @objc func startPairing() { hid.start() }
    @objc func stopPairing() { window.makeFirstResponder(nil); hid.stop() }
    func windowDidResignKey(_ notification: Notification) {
        if let old = notification.object as? NSWindow { old.makeFirstResponder(nil) }
        hid.release()
    }
    func windowWillClose(_ notification:Notification) {
        if let closing = notification.object as? NSWindow, closing === window {
            restartPending = false; connecting = false; padOnly = false
            pad.endCapture(); hid.release(); mirror.stop()
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { !InputPreferences.menuBar }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows:Bool) -> Bool { showMain(); return true }
    func applicationWillTerminate(_ notification:Notification) {
        pad.endCapture(); exitImmersive(restoreMain:false); mirror.shutdown(); hid.stop()
        if let monitor = eventMonitor { NSEvent.removeMonitor(monitor) }
    }
}

// The hosted Intel runner can exercise the pure input encoding code before cross-compilation.
if CommandLine.arguments.contains("--self-test") {
    func expect(_ condition: @autoclosure () -> Bool,_ label:String) {
        if !condition() { fatalError("Self-test failed: " + label) }
    }
    let us = ClipboardKeys.encode("aA1!\n",layout:0)
    expect(us.count == 5,"US text length")
    expect(us[0].0 == 4 && us[0].1 == 0 && us[1].0 == 4 && us[1].1 == 2,"US case")
    expect(us[2].0 == 30 && us[3].1 == 2 && us[4].0 == 40,"US symbols")
    let de = ClipboardKeys.encode("yz",layout:2)
    expect(de.count == 2 && de[0].0 == 29 && de[1].0 == 28,"German Y/Z")
    let fr = ClipboardKeys.encode("aqwz1",layout:3)
    expect(fr.count == 5 && fr[0].0 == 20 && fr[1].0 == 4 && fr[4].1 == 2,"French AZERTY")
    expect(ClipboardKeys.encode("🙂",layout:0).isEmpty,"Unsupported characters")
    expect(HID.keyMap[53] == 41,"Escape usage")
    expect(MirrorQuality.balanced.receiverArguments == ["-fps","60"],"Balanced retains v1.0 negotiation")
    expect(MirrorQuality.sharp.receiverArguments == ["-s","2560x1440@60","-fps","60"],"High quality negotiation")
    expect(MirrorQuality.highRefresh.receiverArguments.last == "120","Experimental refresh request")
    expect(MirrorAudio.receiverArguments(enabled:false) == ["-a"],"Video-only fallback")
    expect(MirrorAudio.receiverArguments(enabled:true).contains("osxaudiosink"),"Native macOS audio")
    var wheel = WheelPacer()
    wheel.add(0.4); expect(wheel.next(at:1) == nil,"Scroll fractional accumulation")
    wheel.add(0.6)
    for i in 0..<3 {
        let time = 1.0+Double(i)*0.017
        expect(wheel.next(at:time) == 1,"Wheel startup lead-in")
        wheel.accepted(1,at:time)
    }
    expect(abs(wheel.pending) < 0.0001,"Wheel displacement consumed once")
    wheel.add(100); expect(wheel.pending == 6,"Wheel backlog bounded")
    wheel.add(-2); expect(wheel.pending == -2,"Wheel reverses without stale backlog")
    expect(wheel.next(at:1.04) == nil,"Wheel spacing")
    expect(wheel.next(at:1.06) == -1,"Wheel reversal")
    wheel.discard(); expect(wheel.next(at:2) == nil,"Wheel idle discard")
    let portrait = PhoneGeometry.size(shortSide:300,ratio:0.5,available:NSSize(width:1000,height:1000),minimum:145)
    let landscape = PhoneGeometry.size(shortSide:300,ratio:2,available:NSSize(width:1000,height:1000),minimum:145)
    expect(portrait.width == 316 && portrait.height == 638,"Portrait bezel geometry")
    expect(landscape.width == 616 && landscape.height == 338,"Landscape bezel geometry")
    let fitted = PhoneGeometry.size(shortSide:500,ratio:2,available:NSSize(width:800,height:500),minimum:145)
    expect(fitted.width <= 800 && fitted.height <= 500,"Landscape fits screen")
    print("iPhoneRemote input encoding, wheel pacing and phone geometry self-tests passed")
} else {
    let app = NSApplication.shared
    let delegate = App()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
