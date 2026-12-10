import AppKit
import AVFoundation
import CoreMedia
import Darwin
import QuartzCore
import CoreFoundation

enum MirrorQuality: Int, CaseIterable {
    case balanced, responsive, sharp, highRefresh
    var title: String {
        switch self {
        case .balanced: return "Balanced (1080p / 60 FPS)"
        case .responsive: return "Low latency (720p / 60 FPS)"
        case .sharp: return "High quality (1440p / 60 FPS)"
        case .highRefresh: return "High refresh (1080p / 120 FPS, experimental)"
        }
    }
    var resolution: String {
        switch self {
        case .balanced: return "1920x1080@60"
        case .responsive: return "1280x720@60"
        case .sharp: return "2560x1440@60"
        case .highRefresh: return "1920x1080@120"
        }
    }
    var fps: String { self == .highRefresh ? "120" : "60" }
    // Balanced uses the exact resolution negotiation from the working v1.0 build.
    var receiverArguments: [String] { self == .balanced ? ["-fps","60"] : ["-s",resolution,"-fps",fps] }
    static var selected: MirrorQuality {
        MirrorQuality(rawValue:UserDefaults.standard.integer(forKey:"mirrorQuality")) ?? .balanced
    }
}

enum MirrorAudio {
    static var enabled: Bool { UserDefaults.standard.object(forKey:"mirrorAudio") as? Bool ?? true }
    static func receiverArguments(enabled:Bool) -> [String] {
        // Native output, with AirPlay's stream gain and CoreAudio's normal
        // system output volume applied independently. No input capture.
        enabled ? ["-as","osxaudiosink","-vol","0.5","-async","no"] : ["-a"]
    }
}

// The AirPlay protocol is handled by the bundled UxPlay helper.
// Its local RTP output is decoded in this app; no Mac screen recording needed.
final class ScreenMirror: NSObject, NetServiceBrowserDelegate {
    let layer = AVSampleBufferDisplayLayer()
    var status: ((String) -> Void)?
    var videoSizeChanged: ((CGSize?) -> Void)?
    private(set) var videoSize: CGSize?
    private var activeQuality = MirrorQuality.balanced
    private(set) var audioEnabled = false
    private var lastVideoAt: TimeInterval = 0
    private var disconnectSince: TimeInterval?
    private var frameCount = 0
    private var packetGaps = 0
    private var displayBackpressure = 0
    private var sampleStart: TimeInterval = 0
    private var sampleFPS: Double = 0
    var performanceSummary: String {
        guard let size = videoSize else { return "No active video stream." }
        return "\(activeQuality.title)\nIncoming picture: \(Int(size.width)) × \(Int(size.height))\nFrames submitted to display: \(String(format:"%.1f",sampleFPS)) per second (recent interval)\nLocal RTP sequence gaps: \(packetGaps)\nDisplay queue stalls: \(displayBackpressure)\nActual screen refresh and end-to-end latency are not measured."
    }
    var running: Bool { process != nil }
    private var process: Process?
    private var stopping = false
    private var stopMessage = "Screen mirroring stopped."
    private var disconnectTimer: Timer?
    private var logOffset: UInt64 = 0
    private var logTail = ""
    private var previousConnections = -1
    private var discoveryBrowser: NetServiceBrowser?
    private var discoveryTimer: Timer?
    private var receiverVisible = false
    private var receiverName = "iPhoneRemote Password"
    private var passwordMode = true
    private var openMode = false
    private var directMode = false
    private var receiverPIN = ""
    private var pairingState = "Waiting for iPhone"
    private var reader: DispatchSourceRead?
    private var socketFD: Int32 = -1
    private var session = UUID()
    private var units = [Data]()
    private var fragment: Data?
    private var timestamp: UInt32?
    private var sequence: UInt16?
    private var damaged = false
    private var sps: Data?
    private var pps: Data?
    private var format: CMVideoFormatDescription?
    private var needKeyframe = true
    private var announced = false

    override init() {
        super.init()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        layer.isHidden = true
    }

    func attach(to view: NSView) {
        view.wantsLayer = true
        layer.removeFromSuperlayer()
        view.layer?.addSublayer(layer)
        resize(to: view.bounds)
    }
    func resize(to rect: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = rect
        CATransaction.commit()
    }

    func start(executable: URL, usePassword: Bool = true, allowUnauthenticated: Bool = false, direct: Bool = false) {
        guard process == nil else { status?("Previous receiver is stopping. Please try again after it closes."); return }
        stopping = false; logOffset = 0; logTail = ""; previousConnections = -1
        activeQuality = .selected
        audioEnabled = MirrorAudio.enabled
        lastVideoAt = 0; disconnectSince = nil
        frameCount = 0; packetGaps = 0; displayBackpressure = 0; sampleFPS = 0
        sampleStart = 0
        let id = UUID()
        session = id
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { status?("Cannot open local video socket."); return }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to:&address) { p in
            p.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.bind(fd,$0,size) }
        }
        guard bound == 0 else { Darwin.close(fd); status?("Cannot bind local video socket."); return }
        var length = size
        let got = withUnsafeMutablePointer(to:&address) { p in
            p.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.getsockname(fd,$0,&length) }
        }
        guard got == 0, fcntl(fd,F_SETFL,O_NONBLOCK) == 0 else { Darwin.close(fd); status?("Cannot configure video socket."); return }
        var capacity: Int32 = 1024*1024
        _ = setsockopt(fd,SOL_SOCKET,SO_RCVBUF,&capacity,socklen_t(MemoryLayout<Int32>.size))
        let port = UInt16(bigEndian:address.sin_port)
        socketFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor:fd,queue:.main)
        // Reuse the receive buffer and avoid copying each complete UDP packet.
        var bytes = [UInt8](repeating:0,count:65536)
        source.setEventHandler { [weak self] in
            guard let self = self, self.session == id, !self.stopping else { return }
            // Bound each batch by wall time as well as packet count to protect HID input.
            let deadline = ProcessInfo.processInfo.systemUptime + 0.003
            for _ in 0..<128 {
                let n = bytes.withUnsafeMutableBytes { Darwin.recv(fd,$0.baseAddress,$0.count,0) }
                if n <= 0 { break }
                self.packet(bytes,count:n)
                if ProcessInfo.processInfo.systemUptime >= deadline { break }
            }
        }
        source.setCancelHandler { Darwin.close(fd) }
        reader = source
        source.resume()
        // Keep a single receiver identity across restarts. Rotate the access
        // password each time, but not the advertised device ID.
        // Show the actual challenge generated by UxPlay, rather than a predicted PIN.
        directMode = direct
        openMode = allowUnauthenticated && !direct
        passwordMode = usePassword && !openMode && !direct
        receiverName = direct ? "iPhoneRemote Direct" : (openMode ? "iPhoneRemote (No Password)" : (passwordMode ? "iPhoneRemote Password" : "iPhoneRemote Display"))
        let accessPassword = passwordMode ? String(Int.random(in:100000...999999)) : ""
        receiverPIN = accessPassword; receiverVisible = false; pairingState = "Waiting for iPhone"
        let defaults = UserDefaults.standard
        let identityKey = direct ? "airplayStableDeviceID-direct-v1" : (openMode ? "airplayStableDeviceID-open-v1" : (passwordMode ? "airplayStableDeviceID-password-v4" : "airplayStableDeviceID-v3"))
        let mac: String
        if let saved = defaults.string(forKey:identityKey), saved.count == 17 {
            mac = saved
        } else {
            mac = ([UInt8(2)] + (0..<5).map { _ in UInt8.random(in:0...255) }).map { String(format:"%02x",$0) }.joined(separator:":")
            defaults.set(mac,forKey:identityKey)
        }
        // Keep the public key stable as well as the device ID; a fresh key
        // for a known receiver can confuse Apple's cached pairing identity.
        let keyDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/iPhoneRemote/AirPlay",isDirectory:true)
        do {
            try FileManager.default.createDirectory(at:keyDirectory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        } catch {
            clearPreview()
            status?("Cannot create private AirPlay pairing storage: \(error.localizedDescription)")
            return
        }
        let keyURL = keyDirectory.appendingPathComponent(direct ? "receiver-direct-v1.pem" : "receiver-v3.pem")
        let registerURL = keyDirectory.appendingPathComponent(direct ? "paired-clients-direct-v1.txt" : "paired-clients-v3.txt")
        let p = Process()
        p.executableURL = executable
        let authentication: [String]
        if direct {
            authentication = ["-p2p","-pin","-key",keyURL.path,"-reg",registerURL.path]
        } else {
            authentication = openMode ? [] : (passwordMode ? ["-pw",accessPassword] : ["-pin","-key",keyURL.path,"-reg",registerURL.path])
        }
        // Preserve the proven v1.0 packetization and authentication. Higher
        // resolution / refresh rates are explicit opt-ins, not forced defaults.
        var arguments: [String] = ["-rc","/dev/null","-n",receiverName,"-nh","-m",mac]
        arguments.append(contentsOf:authentication)
        arguments.append(contentsOf:["-d","1"])
        arguments.append(contentsOf:MirrorAudio.receiverArguments(enabled:audioEnabled))
        arguments.append(contentsOf:activeQuality.receiverArguments)
        let videoPipeline = "pt=96 config-interval=1 ! udpsink host=127.0.0.1 port=\(port) sync=false async=false"
        arguments.append(contentsOf:["-vsync","no","-vrtp",videoPipeline])
        p.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        let runtime = contents.appendingPathComponent("Resources/AirPlay")
        let plugins = runtime.appendingPathComponent("lib/gstreamer-1.0").path
        let registry = FileManager.default.temporaryDirectory.appendingPathComponent("iPhoneRemote-gst-registry-\(id.uuidString).bin")
        env["PATH"] = "/usr/bin:/bin"
        env["G_MESSAGES_DEBUG"] = ""
        env["GST_PLUGIN_SYSTEM_PATH_1_0"] = plugins
        env["GST_PLUGIN_PATH_1_0"] = ""
        env["GST_PLUGIN_SYSTEM_PATH"] = plugins
        env["GST_PLUGIN_PATH"] = ""
        env["GST_PLUGIN_SCANNER"] = contents.appendingPathComponent("Helpers/gst-plugin-scanner").path
        env["GST_PLUGIN_SCANNER_1_0"] = env["GST_PLUGIN_SCANNER"]
        env["GST_REGISTRY_1_0"] = registry.path
        env.removeValue(forKey:"DYLD_LIBRARY_PATH")
        env.removeValue(forKey:"DYLD_FALLBACK_LIBRARY_PATH")
        p.environment = env
        // Capture diagnostic output without blocking on an undrained pipe.
        let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("iPhoneRemote-airplay-\(id.uuidString).log")
        guard FileManager.default.createFile(atPath:logURL.path,contents:nil,attributes:[.posixPermissions:0o600]),
              let log = try? FileHandle(forWritingTo:logURL) else {
            stop(notify:false)
            status?("Could not create local receiver diagnostic log.")
            return
        }
        p.standardOutput = log
        p.standardError = log
        p.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            try? log.close()
            var output = ""
            if let read = try? FileHandle(forReadingFrom:logURL) {
                let size = (try? read.seekToEnd()) ?? 0
                try? read.seek(toOffset:size > 16384 ? size-16384 : 0)
                if let data = try? read.readToEnd() {
                    output = String(decoding:data,as:UTF8.self)
                }
                try? read.close()
            }
            try? FileManager.default.removeItem(at:logURL)
            try? FileManager.default.removeItem(at:registry)
            // Never include PINs, client identifiers or raw protocol logs in a popup.
            let lines = output.components(separatedBy:.newlines).filter { !$0.contains("CLIENT MUST NOW ENTER PIN") && !$0.contains("DeviceID") && !$0.contains("PK =") }
            let errors = lines.filter { line in
                let lower = line.lowercased()
                return lower.contains("error") || lower.contains("not found") || lower.contains("failed") || lower.contains("invalid") || lower.contains("missing") || lower.contains("denied") || lower.contains("cannot") || lower.contains("authentication failure")
            }
            let details = (errors.isEmpty ? lines.filter{ !$0.trimmingCharacters(in:.whitespaces).isEmpty } : errors).suffix(6).joined(separator:"\n")
            DispatchQueue.main.async {
                guard let self = self, self.session == id else { return }
                let expected = self.stopping
                let message = self.stopMessage
                let failedDirect = self.directMode
                self.process = nil; self.stopping = false
                self.clearPreview()
                if expected || code == 0 { self.status?(expected ? message : "Screen receiver stopped."); return }
                self.status?("AirPlay receiver exited (\(code)). " + (details.isEmpty ? "No diagnostic output." : "See receiver diagnostics."))
                let alert = NSAlert()
                alert.messageText = "Screen mirroring could not start"
                alert.informativeText = "Receiver exit code: \(code)\n\n" + (details.isEmpty ? "No diagnostic output was produced." : "Receiver reported a startup error.") + "\n\nTry Balanced video quality, or disable iPhone audio in the phone menu and reconnect. Also check Local Network permission."
                if failedDirect {
                    alert.informativeText += "\n\nDirect Connect requires macOS AirPlay Receiver enabled in System Settings > General > AirDrop & Continuity. Keep Wi-Fi and Bluetooth on. If the receiver is already enabled, try turning it off and back on, or switch iPhoneRemote back to standard Wi-Fi mode."
                }
                alert.addButton(withTitle:"OK")
                alert.addButton(withTitle:"Copy Error")
                if alert.runModal() == .alertSecondButtonReturn {
                    NSPasteboard.general.clearContents()
                    let reason = failedDirect && output.contains("AirplayReceiverEnabled") ? "\nCheck macOS AirPlay Receiver setting." : ""
                    NSPasteboard.general.setString("AirPlay receiver exit code: \(code)" + reason,forType:.string)
                }
            }
        }
        do {
            try p.run()
            process = p
            status?(direct ? "Starting Direct Connect… Select iPhoneRemote Direct on your nearby iPhone. A first-time PIN may appear here." : "Starting AirPlay discovery…")
            startDiscoveryCheck(id)
            let timer = Timer(timeInterval:0.5,repeats:true) { [weak self] _ in
                guard let self = self, self.session == id, !self.stopping else { return }
                self.pollDisconnect(logURL)
            }
            disconnectTimer = timer
            RunLoop.main.add(timer,forMode:.common)
        } catch {
            try? log.close()
            try? FileManager.default.removeItem(at:logURL)
            stop(notify:false)
            status?("Unable to start screen mirroring: \(error.localizedDescription)")
        }
    }

    // Verify discovery independently of Process.run(): a running helper
    // alone does not establish that its Bonjour record is visible.
    private func startDiscoveryCheck(_ id:UUID) {
        let browser = NetServiceBrowser()
        discoveryBrowser = browser
        browser.delegate = self
        browser.searchForServices(ofType:"_airplay._tcp.",inDomain:"local.")
        let timer = Timer(timeInterval:12,repeats:false) { [weak self] _ in
            guard let self = self, self.session == id, self.running, !self.stopping, !self.receiverVisible, !self.announced else { return }
            if self.directMode {
                if self.pairingState == "Waiting for iPhone" { self.status?("Direct Connect is running. Select \(self.receiverName) on your nearby iPhone. Keep Wi-Fi and Bluetooth on; the first-time PIN will appear here.") }
                return
            }
            let credential = self.passwordMode ? " · Password: \(self.receiverPIN)" : ""
            self.status?("AirPlay is running, but Bonjour discovery is not confirmed. Check Local Network permission and Wi-Fi. Receiver: \(self.receiverName)" + credential)
        }
        discoveryTimer = timer
        RunLoop.main.add(timer,forMode:.common)
    }

    func netServiceBrowser(_ browser:NetServiceBrowser,didFind service:NetService,moreComing:Bool) {
        guard browser === discoveryBrowser, running, !stopping, service.name == receiverName else { return }
        receiverVisible = true
        discoveryTimer?.invalidate(); discoveryTimer = nil
        if !announced && pairingState == "Waiting for iPhone" {
            if directMode && pairingState != "Waiting for iPhone" { return }
            let instructions = directMode ? " First-time pairing PIN will appear here." : (openMode ? " No password required." : (passwordMode ? " Password: \(receiverPIN)" : "; the PIN will appear here."))
            status?("AirPlay ready. Select \(receiverName)." + instructions)
        }
    }

    func netServiceBrowser(_ browser:NetServiceBrowser,didNotSearch errorDict:[String:NSNumber]) {
        guard browser === discoveryBrowser, running, !stopping, !announced else { return }
        if directMode { return } // Infrastructure browsing cannot confirm an AWDL-only advertisement.
        status?("Bonjour discovery check failed (\(errorDict["NSNetServicesErrorCode"]?.intValue ?? 0)). Check Local Network permission. Receiver: \(receiverName)")
    }

    // Debug connection-count messages are emitted by the pinned UxPlay
    // version. Only auto-stop after video was actually displayed.
    private func pollDisconnect(_ url: URL) {
        guard let read = try? FileHandle(forReadingFrom:url) else { return }
        defer { try? read.close() }
        guard let size = try? read.seekToEnd() else { return }
        if size <= logOffset { checkDisconnected(); return }
        let from = max(logOffset,size > 65536 ? size-65536 : 0)
        try? read.seek(toOffset:from)
        guard let data = try? read.readToEnd() else { return }
        logOffset = size
        let combined = logTail + String(decoding:data,as:UTF8.self)
        var lines = combined.components(separatedBy:"\n")
        logTail = String((lines.popLast() ?? "").suffix(2048))
        let now = ProcessInfo.processInfo.systemUptime
        for line in lines {
            // These exact messages are emitted by UxPlay 1.73.7. Only expose
            // the challenge and a fixed diagnostic label, not raw debug data.
            if !announced && !openMode {
                if let range = line.range(of:"CLIENT MUST NOW ENTER PIN = \"") {
                    let candidate = String(line[range.upperBound...].prefix(4))
                    if candidate.count == 4 && candidate.allSatisfy({ $0.isASCII && $0.isNumber }) {
                        receiverPIN = candidate
                        pairingState = "Enter PIN"
                        status?("Enter this AirPlay PIN: \(candidate)")
                    }
                } else if line.contains("Client authentication success") {
                    pairingState = "Password verified"
                    status?("Password accepted. Waiting for video…")
                } else if line.contains("Client authentication failure") || line.contains("authentication failure: count") || line.contains("authentication rejected (nonce mismatch)") {
                    pairingState = "Password rejected"
                    status?("Password authentication rejected by receiver. Password: \(receiverPIN)")
                } else if line.contains("Client Authentication Failure (client proof not validated)") {
                    pairingState = "PIN proof rejected"
                    status?("AirPlay authentication failed: PIN proof rejected. If prompted again, use the new PIN shown here.")
                } else if line.contains("pair-pin-setup (step 3): client authentication failed") {
                    pairingState = "Pairing key confirmation failed"
                    status?("AirPlay authentication failed: pairing key confirmation (step 3).")
                } else if line.contains("Incorrect pair-verify signature") {
                    pairingState = "Pair verification signature rejected"
                    status?("AirPlay authentication failed: pairing signature rejected.")
                } else if line.contains("returning client's pairing registration not found") {
                    pairingState = "Previous registration not found"
                    status?("AirPlay pairing registration was not found. Stop mirroring and try connecting again.")
                } else if line.contains("pair-pin-setup success") || line.contains("pair-verify: signature is verified") {
                    pairingState = "Pairing verified"
                    status?("AirPlay pairing verified. Waiting for video…")
                }
            }
            if let range = line.range(of:"Open connections:"),
               let count = Int(line[range.upperBound...].trimmingCharacters(in:.whitespacesAndNewlines)) {
                if count == 0 && previousConnections > 0 { disconnectSince = now }
                if count > 0 { disconnectSince = nil }
                previousConnections = count
            }
        }
        checkDisconnected()
    }

    private func checkDisconnected() {
        // Audio and video can open/close separate connections. Do not tear
        // down the receiver for a brief zero-count transition or while frames
        // are still arriving, e.g. during renegotiation or device rotation.
        guard announced, previousConnections == 0, let since = disconnectSince else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now-since >= 2 && now-lastVideoAt >= 2 {
            stop(message:"iPhone disconnected. Screen mirroring stopped.")
        }
    }

    private func clearPreview() {
        discoveryTimer?.invalidate(); discoveryTimer = nil
        discoveryBrowser?.stop(); discoveryBrowser?.delegate = nil; discoveryBrowser = nil
        receiverVisible = false; receiverPIN = ""
        audioEnabled = false; disconnectSince = nil; lastVideoAt = 0
        disconnectTimer?.invalidate(); disconnectTimer = nil
        reader?.cancel(); reader = nil; socketFD = -1
        units.removeAll(); fragment = nil; timestamp = nil; sequence = nil; damaged = false
        sps = nil; pps = nil; format = nil; needKeyframe = true; announced = false
        layer.flushAndRemoveImage(); layer.isHidden = true
        if videoSize != nil { videoSize = nil; videoSizeChanged?(nil) }
    }

    func stop(notify:Bool = true, message:String = "Screen mirroring stopped. Bluetooth control is still available.") {
        clearPreview()
        guard let p = process else { if notify { status?(message) }; return }
        guard !stopping else { return }
        stopping = true; stopMessage = message
        if notify { status?("Stopping screen receiver…") }
        if p.isRunning { p.terminate() }
        // Do not start another helper until the old one has exited. Allow
        // Bonjour to unregister gracefully, then enforce termination if stuck.
        DispatchQueue.main.asyncAfter(deadline:.now()+3) { [weak self, weak p] in
            guard let self = self, let p = p, self.process === p, self.stopping, p.isRunning else { return }
            Darwin.kill(p.processIdentifier,SIGKILL)
        }
    }

    func shutdown() {
        stop(notify:false)
        // App termination cannot rely on a future main-queue callback.
        if let p = process, p.isRunning {
            let deadline = Date().addingTimeInterval(1)
            while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval:0.025) }
            if p.isRunning { Darwin.kill(p.processIdentifier,SIGKILL) }
        }
    }

    private func packet(_ b:[UInt8],count:Int) {
        guard !stopping, count >= 12, count <= b.count, b[0] >> 6 == 2, b[1] & 0x7F == 96 else { return }
        var offset = 12 + Int(b[0] & 0x0F)*4
        guard offset <= count else { return }
        if b[0] & 0x10 != 0 {
            guard offset+4 <= count else { return }
            offset += 4 + (Int(b[offset+2])<<8 | Int(b[offset+3]))*4
        }
        let end = count - (b[0] & 0x20 != 0 ? Int(b[count-1]) : 0)
        guard offset < end, end <= count else { return }
        let seq = UInt16(b[2])<<8 | UInt16(b[3])
        let ts = UInt32(b[4])<<24 | UInt32(b[5])<<16 | UInt32(b[6])<<8 | UInt32(b[7])
        if let old = timestamp, old != ts {
            if !units.isEmpty || fragment != nil { needKeyframe = true }
            units.removeAll(); fragment = nil; damaged = false
        }
        timestamp = ts
        if let previous = sequence, seq != previous &+ 1 {
            packetGaps += 1
            units.removeAll(); fragment = nil; damaged = true; needKeyframe = true
        }
        sequence = seq
        let payload = Array(b[offset..<end])
        let kind = payload[0] & 0x1F
        if kind >= 1 && kind <= 23 {
            units.append(Data(payload))
        } else if kind == 24 {
            var i = 1
            while i+2 <= payload.count {
                let n = Int(payload[i])<<8 | Int(payload[i+1]); i += 2
                guard n > 0, i+n <= payload.count else { damaged = true; break }
                units.append(Data(payload[i..<i+n])); i += n
            }
        } else if kind == 28, payload.count >= 2 {
            let header = payload[1]
            if header & 0x80 != 0 {
                fragment = Data([(payload[0]&0xE0)|(header&0x1F)])
            }
            if fragment != nil {
                fragment?.append(contentsOf:payload.dropFirst(2))
                if (fragment?.count ?? 0) > 8*1024*1024 { fragment = nil; damaged = true }
                if header & 0x40 != 0, let unit = fragment { units.append(unit); fragment = nil }
            } else { damaged = true }
        }
        if units.count > 256 || units.reduce(0,{$0+$1.count}) > 12*1024*1024 {
            units.removeAll(); fragment = nil; damaged = true
        }
        if b[1] & 0x80 != 0 {
            if !damaged && fragment == nil { frame(units) } else { needKeyframe = true }
            units.removeAll(); fragment = nil; damaged = false
        }
    }

    private func frame(_ nals:[Data]) {
        var picture = Data()
        var keyframe = false
        var changed = false
        for nal in nals {
            guard let first = nal.first else { continue }
            let type = first & 0x1F
            if type == 7 { if sps != nal { sps = nal; changed = true }; continue }
            if type == 8 { if pps != nal { pps = nal; changed = true }; continue }
            if type == 5 { keyframe = true }
            if type != 1 && type != 5 && type != 6 { continue }
            var len = UInt32(nal.count).bigEndian
            withUnsafeBytes(of:&len) { picture.append(contentsOf:$0) }
            picture.append(nal)
        }
        if changed { format = nil; needKeyframe = true; layer.flushAndRemoveImage() }
        guard !picture.isEmpty, !needKeyframe || keyframe else { return }
        if format == nil, let sps = sps, let pps = pps {
            let a = [UInt8](sps), b = [UInt8](pps)
            _ = a.withUnsafeBufferPointer { ap in
                b.withUnsafeBufferPointer { bp in
                    guard let aa = ap.baseAddress, let bb = bp.baseAddress else { return OSStatus(-1) }
                    let ptrs = [aa,bb]; let sizes = [a.count,b.count]
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator:kCFAllocatorDefault,parameterSetCount:2,parameterSetPointers:ptrs,parameterSetSizes:sizes,nalUnitHeaderLength:4,formatDescriptionOut:&format)
                }
            }
        }
        guard let format = format else { return }
        if layer.status == .failed { layer.flush(); needKeyframe = true }
        guard !needKeyframe || keyframe else { return }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator:kCFAllocatorDefault,memoryBlock:nil,blockLength:picture.count,blockAllocator:kCFAllocatorDefault,customBlockSource:nil,offsetToData:0,dataLength:picture.count,flags:0,blockBufferOut:&block) == noErr, let block = block else { return }
        let copied = picture.withUnsafeBytes { p in CMBlockBufferReplaceDataBytes(with:p.baseAddress!,blockBuffer:block,offsetIntoDestination:0,dataLength:picture.count) }
        guard copied == noErr else { return }
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration:.invalid,presentationTimeStamp:.zero,decodeTimeStamp:.invalid)
        var size = picture.count
        guard CMSampleBufferCreateReady(allocator:kCFAllocatorDefault,dataBuffer:block,formatDescription:format,sampleCount:1,sampleTimingEntryCount:1,sampleTimingArray:&timing,sampleSizeEntryCount:1,sampleSizeArray:&size,sampleBufferOut:&sample) == noErr, let sample = sample else { return }
        if let array = CMSampleBufferGetSampleAttachmentsArray(sample,createIfNecessary:true), CFArrayGetCount(array) > 0, let raw = CFArrayGetValueAtIndex(array,0), let yes = kCFBooleanTrue {
            let dictionary = unsafeBitCast(raw,to:CFMutableDictionary.self)
            CFDictionarySetValue(dictionary,Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),Unmanaged.passUnretained(yes).toOpaque())
        }
        if !layer.isReadyForMoreMediaData { displayBackpressure += 1; layer.flush(); needKeyframe = true; if !keyframe { return } }
        layer.enqueue(sample); needKeyframe = false; layer.isHidden = false
        let now = ProcessInfo.processInfo.systemUptime
        lastVideoAt = now
        if sampleStart == 0 { sampleStart = now; frameCount = 0 }
        frameCount += 1
        if now-sampleStart >= 1 {
            sampleFPS = Double(frameCount)/max(0.001,now-sampleStart)
            sampleStart = now; frameCount = 0
        }
        // Use the decoded display dimensions, including clean aperture and pixel aspect.
        let dimensions = CMVideoFormatDescriptionGetPresentationDimensions(format,usePixelAspectRatio:true,useCleanAperture:true)
        if dimensions.width.isFinite && dimensions.height.isFinite && dimensions.width > 0 && dimensions.height > 0 && dimensions != videoSize {
            videoSize = dimensions
            videoSizeChanged?(dimensions)
        }
        if !announced {
            announced = true
            status?("Live screen — click the preview to capture input; use your exit shortcut to release.")
        }
    }
}
