import AppKit
import CoreBluetooth

// A foreground-only Bluetooth LE HID peripheral. No global event taps.
final class HID: NSObject, CBPeripheralManagerDelegate {
    var status: ((String) -> Void)?
    private var manager: CBPeripheralManager!
    private var keyboard: CBMutableCharacteristic!
    private var mouse: CBMutableCharacteristic!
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
    func start() {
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
            0x05,0x01,0x09,0x30,0x09,0x31,0x09,0x38,0x15,0x81,0x25,0x7F,
            0x75,0x08,0x95,0x03,0x81,0x06,0xC0,0xC0
        ]
        let reportMap = CBMutableCharacteristic(type: uuid("2A4B"), properties: .read, value: Data(map), permissions: .readEncryptionRequired)
        let info = CBMutableCharacteristic(type: uuid("2A4A"), properties: .read, value: Data([0x11,0x01,0,2]), permissions: .readable)
        mode = CBMutableCharacteristic(type: uuid("2A4E"), properties: [.read,.writeWithoutResponse], value: nil, permissions: [.readable,.writeable])
        control = CBMutableCharacteristic(type: uuid("2A4C"), properties: .writeWithoutResponse, value: nil, permissions: .writeEncryptionRequired)
        let service = CBMutableService(type: uuid("00001812-0000-1000-8000-00805F9B34FB"), primary: true)
        service.characteristics = [info, reportMap, mode, control, keyboard, output, mouse]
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
        case .poweredOff: published = false; publishing = false; pendingServices.removeAll(); active = nil; subscribers.removeAll(); queue.removeAll(); status?("Bluetooth is off.")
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
        guard enabled, characteristic === keyboard || characteristic === mouse else { return }
        if let active = active, active.identifier != central.identifier { return }
        active = central
        subscribers.insert(central.identifier)
        if let c = characteristic as? CBMutableCharacteristic {
            _ = manager.updateValue(Data(repeating: 0, count: c === keyboard ? 8 : 4), for: c, onSubscribedCentrals: [central])
        }
        manager.stopAdvertising()
        status?("Paired — click the control pad to send input.")
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard active?.identifier == central.identifier else { return }
        if keyboard.subscribedCentrals?.contains(where: { $0.identifier == central.identifier }) != true &&
            mouse.subscribedCentrals?.contains(where: { $0.identifier == central.identifier }) != true {
            active = nil; subscribers.removeAll(); queue.removeAll(); keys.removeAll(); buttons = 0; modifier = 0
            if enabled { manager.startAdvertising([CBAdvertisementDataLocalNameKey: "iPhoneRemote", CBAdvertisementDataServiceUUIDsKey: [uuid("1812")]]) }
        }
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        let value: Data
        if request.characteristic === keyboard { value = keyboardData() }
        else if request.characteristic === mouse { value = Data([buttons,0,0,0]) }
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
            queue = [(keyboardData(),keyboard),(Data([buttons,0,0,0]),mouse)]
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
    func key(_ event: NSEvent, down: Bool) {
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
        keys.removeAll(); modifier = 0; buttons = 0
        send(keyboardData(), keyboard); pointer()
    }
    static let keyMap: [UInt16:UInt8] = [
        0:4,1:22,2:7,3:9,4:11,5:10,6:29,7:27,8:6,9:25,11:5,12:20,13:26,14:8,15:21,16:28,17:23,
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
    static func register() { UserDefaults.standard.register(defaults:[mouseKey:defaultMouse,scrollKey:defaultScroll]) }
    static var mouse: Double { UserDefaults.standard.double(forKey:mouseKey) }
    static var scroll: Double { UserDefaults.standard.double(forKey:scrollKey) }
}
final class ImmersiveWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
final class Pad: NSView {
    let hid: HID
    private var tracking: NSTrackingArea?
    private var focused = false
    var onExit: (() -> Void)?
    var onSettings: (() -> Void)?
    private var remainderX = 0.0
    private var remainderY = 0.0
    private var remainderScroll = 0.0
    private func resetMotion() { remainderX = 0; remainderY = 0; remainderScroll = 0 }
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
    override func resignFirstResponder() -> Bool { resetMotion(); focused = false; hid.release(); needsDisplay = true; return true }
    override func updateTrackingAreas() {
        if let tracking = tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect,.activeInKeyWindow,.mouseMoved,.mouseEnteredAndExited], owner: self, userInfo: nil)
        addTrackingArea(area); tracking = area
        super.updateTrackingAreas()
    }
    override func draw(_ dirtyRect: NSRect) {
        (focused ? NSColor.controlAccentColor.withAlphaComponent(0.12) : NSColor.controlBackgroundColor).setFill()
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 16, yRadius: 16)
        box.fill()
        (focused ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke(); box.lineWidth = 2; box.stroke()
        let text = focused ? "Control pad active" : "Click to activate control pad"
        let a: [NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize: 19,weight: .semibold),.foregroundColor:NSColor.labelColor]
        let s = (text as NSString).size(withAttributes: a)
        (text as NSString).draw(at: NSPoint(x:(bounds.width-s.width)/2,y:bounds.midY+8),withAttributes:a)
        let hint = isFullScreenPad
            ? "Move • Click • Scroll • Type   |   ⌥ Esc to exit full screen   |   ⌘ , Settings"
            : "Move • Click • Scroll • Type   |   ⌥ Esc to release"
        let b: [NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize: 12),.foregroundColor:NSColor.secondaryLabelColor]
        let hs = (hint as NSString).size(withAttributes:b)
        (hint as NSString).draw(at:NSPoint(x:(bounds.width-hs.width)/2,y:bounds.midY-22),withAttributes:b)
    }
    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.control,.option,.shift,.command])
        if event.keyCode == 53 && mods == .option {
            hid.release()
            if let onExit = onExit { onExit() } else { window?.makeFirstResponder(nil) }
            return
        }
        if event.keyCode == 43 && mods == .command {
            hid.release(); onSettings?(); return
        }
        hid.flags(event); hid.key(event,down:true)
    }
    override func keyUp(with event: NSEvent) { hid.key(event,down:false) }
    override func flagsChanged(with event: NSEvent) { hid.flags(event) }
    private func motion(_ e:NSEvent) {
        guard focused else { return }
        let dx = Self.whole(Double(e.deltaX)*InputPreferences.mouse,&remainderX)
        let dy = Self.whole(Double(e.deltaY)*InputPreferences.mouse,&remainderY)
        if dx != 0 || dy != 0 { hid.pointer(dx:dx,dy:dy) }
    }
    override func mouseMoved(with e:NSEvent) { motion(e) }
    override func mouseDragged(with e:NSEvent) { motion(e) }
    override func rightMouseDragged(with e:NSEvent) { motion(e) }
    override func mouseDown(with e:NSEvent) {
        if !focused { window?.makeFirstResponder(self); return }
        hid.pointer(button:1,down:true)
    }
    override func mouseUp(with e:NSEvent) { if focused { hid.pointer(button:1,down:false) } }
    override func rightMouseDown(with e:NSEvent) { if focused { hid.pointer(button:2,down:true) } }
    override func rightMouseUp(with e:NSEvent) { if focused { hid.pointer(button:2,down:false) } }
    override func scrollWheel(with e:NSEvent) {
        guard focused else { return }
        let wheel = Self.whole(Double(e.scrollingDeltaY)*InputPreferences.scroll,&remainderScroll)
        if wheel != 0 { hid.pointer(wheel:wheel) }
    }
}

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var hid: HID!
    var pad: Pad!
    private var immersiveWindow: ImmersiveWindow?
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
        window = NSWindow(contentRect:NSRect(x:0,y:0,width:640,height:430),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        window.title = "iPhoneRemote"; window.minSize = NSSize(width:480,height:340); window.delegate = self
        window.collectionBehavior.insert(.fullScreenNone)
        let root = NSView(); window.contentView = root
        let title = NSTextField(labelWithString:"iPhoneRemote"); title.font = .systemFont(ofSize:28,weight:.bold)
        let subtitle = NSTextField(wrappingLabelWithString:"Bluetooth keyboard and mouse · No iPhone app required")
        subtitle.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize:13,weight:.medium)
        status.isSelectable = true
        status.maximumNumberOfLines = 4
        let start = NSButton(title:"Start pairing",target:self,action:#selector(startPairing))
        let stop = NSButton(title:"Stop",target:self,action:#selector(stopPairing))
        let fullScreen = NSButton(title:"Full Screen Control Pad",target:self,action:#selector(togglePadFullScreen))
        let buttons = NSStackView(views:[start,stop,fullScreen]); buttons.orientation = .horizontal; buttons.spacing = 8
        let instructions = NSTextField(wrappingLabelWithString:"On iPhone, open Settings > Accessibility > Touch > AssistiveTouch and enable it for mouse input. Pair in Bluetooth settings.")
        instructions.textColor = .secondaryLabelColor
        let stack = NSStackView(views:[title,subtitle,status,buttons,pad,instructions])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:24),
            stack.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-24),
            stack.topAnchor.constraint(equalTo:root.topAnchor,constant:24),
            stack.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-24),
            pad.widthAnchor.constraint(equalTo:stack.widthAnchor),
            pad.heightAnchor.constraint(greaterThanOrEqualToConstant:100),
            status.widthAnchor.constraint(equalTo:stack.widthAnchor),
            status.heightAnchor.constraint(greaterThanOrEqualToConstant:58),
            instructions.widthAnchor.constraint(equalTo:stack.widthAnchor)
        ])
        hid.status = { [weak self] text in
            NSLog("iPhoneRemote Bluetooth: %@", text)
            self?.status.stringValue = text
        }
        let menu = NSMenu(); let item = NSMenuItem(); menu.addItem(item)
        let appMenu = NSMenu()
        let settingsItem = NSMenuItem(title:"Settings…",action:#selector(showSettings),keyEquivalent:",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle:"Quit iPhoneRemote",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        item.submenu = appMenu
        NSApp.mainMenu = menu
        window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
    }
    @objc func togglePadFullScreen() {
        if immersiveWindow != nil { exitImmersive(); return }
        guard let screen = window.screen ?? NSScreen.main else { return }
        window.makeFirstResponder(nil); hid.release()
        let full = ImmersiveWindow(contentRect:screen.frame,styleMask:[.borderless],backing:.buffered,defer:false,screen:screen)
        full.isReleasedWhenClosed = false
        full.setFrame(screen.frame,display:true)
        full.collectionBehavior = [.moveToActiveSpace]
        full.acceptsMouseMovedEvents = true
        full.delegate = self
        let largePad = Pad(hid:hid)
        largePad.isFullScreenPad = true
        largePad.onExit = { [weak self] in self?.exitImmersive() }
        largePad.onSettings = { [weak self] in self?.showSettings() }
        full.contentView = largePad
        immersiveWindow = full
        savedPresentation = NSApp.presentationOptions
        NSApp.presentationOptions = [.hideDock,.hideMenuBar]
        full.makeKeyAndOrderFront(nil)
        full.makeFirstResponder(largePad)
    }
    private func exitImmersive(restoreMain:Bool = true) {
        guard let full = immersiveWindow else { return }
        immersiveWindow = nil
        full.makeFirstResponder(nil); hid.release()
        NSApp.presentationOptions = savedPresentation ?? []
        savedPresentation = nil
        full.orderOut(nil); full.close()
        if restoreMain { window.makeKeyAndOrderFront(nil); window.makeFirstResponder(nil) }
    }
    @objc func showSettings() {
        exitImmersive()
        window.makeFirstResponder(nil); hid.release()
        if let settings = settingsWindow {
            refreshSettings(); settings.makeKeyAndOrderFront(nil); return
        }
        let settings = NSWindow(contentRect:NSRect(x:0,y:0,width:450,height:260),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        settings.title = "iPhoneRemote Settings"; settings.isReleasedWhenClosed = false
        let root = NSView(); settings.contentView = root
        let heading = NSTextField(labelWithString:"Control Pad")
        heading.font = .systemFont(ofSize:21,weight:.semibold)
        let description = NSTextField(wrappingLabelWithString:"Change pointer and scroll speed. Preferences are saved automatically.")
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
        let stack = NSStackView(views:[heading,description,mouseRow,scrollRow,buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 16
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
    private func refreshSettings() {
        mouseSlider.doubleValue = InputPreferences.mouse
        scrollSlider.doubleValue = InputPreferences.scroll
        mouseValue.stringValue = "\(Int((mouseSlider.doubleValue * 100).rounded()))%"
        scrollValue.stringValue = "\(Int((scrollSlider.doubleValue * 100).rounded()))%"
    }
    @objc func saveSettings() {
        UserDefaults.standard.set(mouseSlider.doubleValue,forKey:InputPreferences.mouseKey)
        UserDefaults.standard.set(scrollSlider.doubleValue,forKey:InputPreferences.scrollKey)
        refreshSettings()
    }
    @objc func resetSettings() {
        UserDefaults.standard.set(InputPreferences.defaultMouse,forKey:InputPreferences.mouseKey)
        UserDefaults.standard.set(InputPreferences.defaultScroll,forKey:InputPreferences.scrollKey)
        refreshSettings()
    }
    @objc func closeSettings() {
        settingsWindow?.orderOut(nil); window.makeKeyAndOrderFront(nil)
    }
    func applicationDidResignActive(_ notification:Notification) {
        exitImmersive(restoreMain:false); hid.release()
    }
    @objc func startPairing() { hid.start() }
    @objc func stopPairing() { window.makeFirstResponder(nil); hid.stop() }
    func windowDidResignKey(_ notification: Notification) {
        if let old = notification.object as? NSWindow { old.makeFirstResponder(nil) }
        hid.release()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification:Notification) { exitImmersive(restoreMain:false); hid.stop() }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
