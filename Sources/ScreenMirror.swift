import AppKit
import AVFoundation
import CoreMedia
import Darwin
import QuartzCore
import CoreFoundation

// The AirPlay protocol is handled by the bundled UxPlay helper.
// Its local RTP output is decoded in this app; no Mac screen recording needed.
final class ScreenMirror: NSObject, NetServiceBrowserDelegate {
    let layer = AVSampleBufferDisplayLayer()
    var status: ((String) -> Void)?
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
    private var receiverName = "iPhoneRemote Display"
    private var receiverPIN = ""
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

    func start(executable: URL) {
        guard process == nil else { status?("Previous receiver is stopping. Please try again after it closes."); return }
        stopping = false; logOffset = 0; logTail = ""; previousConnections = -1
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
        source.setEventHandler { [weak self] in
            guard let self = self, self.session == id else { return }
            // Bound each batch to avoid starving AppKit input.
            var bytes = [UInt8](repeating:0,count:65536)
            for _ in 0..<96 {
                let n = bytes.withUnsafeMutableBytes { Darwin.recv(fd,$0.baseAddress,$0.count,0) }
                if n <= 0 { break }
                self.packet(Array(bytes.prefix(n)))
            }
        }
        source.setCancelHandler { Darwin.close(fd) }
        reader = source
        source.resume()
        // Keep a single receiver identity across restarts. Rotate the access
        // password each time, but not the advertised device ID.
        let pin = String(Int.random(in:1000...9999))
        receiverPIN = pin; receiverVisible = false
        let defaults = UserDefaults.standard
        let identityKey = "airplayStableDeviceID-v3"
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
        let keyURL = keyDirectory.appendingPathComponent("receiver-v3.pem")
        let p = Process()
        p.executableURL = executable
        p.arguments = ["-rc","/dev/null","-n",receiverName,"-nh","-m",mac,"-pin",pin,"-key",keyURL.path,"-d","1","-a","-fps","60","-vsync","no","-vrtp","pt=96 config-interval=1 ! udpsink host=127.0.0.1 port=\(port) sync=false async=false"]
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
            let lines = output.replacingOccurrences(of:pin,with:"[PIN]").components(separatedBy:.newlines)
            let errors = lines.filter { line in
                let lower = line.lowercased()
                return lower.contains("error") || lower.contains("not found") || lower.contains("failed") || lower.contains("invalid") || lower.contains("missing") || lower.contains("denied") || lower.contains("cannot") || lower.contains("authentication failure")
            }
            let details = (errors.isEmpty ? lines.filter{ !$0.trimmingCharacters(in:.whitespaces).isEmpty } : errors).suffix(6).joined(separator:"\n")
            DispatchQueue.main.async {
                guard let self = self, self.session == id else { return }
                let expected = self.stopping
                let message = self.stopMessage
                self.process = nil; self.stopping = false
                self.clearPreview()
                if expected || code == 0 { self.status?(expected ? message : "Screen receiver stopped."); return }
                self.status?("AirPlay receiver exited (\(code)). " + (details.isEmpty ? "No diagnostic output." : String(details.prefix(1000))))
                let alert = NSAlert()
                alert.messageText = "Screen mirroring could not start"
                alert.informativeText = "Receiver exit code: \(code)\n\n" + (details.isEmpty ? "No diagnostic output was produced." : String(details.prefix(3000)))
                alert.addButton(withTitle:"OK")
                alert.addButton(withTitle:"Copy Error")
                if alert.runModal() == .alertSecondButtonReturn {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("AirPlay exit \(code):\n" + details,forType:.string)
                }
            }
        }
        do {
            try p.run()
            process = p
            status?("Starting AirPlay discovery…")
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
            self.status?("AirPlay is running, but Bonjour discovery is not confirmed. Check Local Network permission and Wi-Fi. Receiver: \(self.receiverName) · PIN: \(self.receiverPIN)")
        }
        discoveryTimer = timer
        RunLoop.main.add(timer,forMode:.common)
    }

    func netServiceBrowser(_ browser:NetServiceBrowser,didFind service:NetService,moreComing:Bool) {
        guard browser === discoveryBrowser, running, !stopping, service.name == receiverName else { return }
        receiverVisible = true
        discoveryTimer?.invalidate(); discoveryTimer = nil
        if !announced { status?("AirPlay ready. Select \(receiverName) in Screen Mirroring. PIN: \(receiverPIN)") }
    }

    func netServiceBrowser(_ browser:NetServiceBrowser,didNotSearch errorDict:[String:NSNumber]) {
        guard browser === discoveryBrowser, running, !stopping, !announced else { return }
        status?("Bonjour discovery check failed (\(errorDict["NSNetServicesErrorCode"]?.intValue ?? 0)). Check Local Network permission. Receiver: \(receiverName) · PIN: \(receiverPIN)")
    }

    // Debug connection-count messages are emitted by the pinned UxPlay
    // version. Only auto-stop after video was actually displayed.
    private func pollDisconnect(_ url: URL) {
        guard let read = try? FileHandle(forReadingFrom:url) else { return }
        defer { try? read.close() }
        guard let size = try? read.seekToEnd(), size > logOffset else { return }
        let from = max(logOffset,size > 65536 ? size-65536 : 0)
        try? read.seek(toOffset:from)
        guard let data = try? read.readToEnd() else { return }
        logOffset = size
        let combined = logTail + String(decoding:data,as:UTF8.self)
        var lines = combined.components(separatedBy:"\n")
        logTail = String((lines.popLast() ?? "").suffix(2048))
        var disconnected = false
        for line in lines {
            if let range = line.range(of:"Open connections:"),
               let count = Int(line[range.upperBound...].trimmingCharacters(in:.whitespacesAndNewlines)) {
                if count == 0 && previousConnections > 0 { disconnected = true }
                previousConnections = count
            }
        }
        if announced && disconnected && previousConnections == 0 {
            stop(message:"iPhone disconnected. Screen mirroring stopped.")
        }
    }

    private func clearPreview() {
        discoveryTimer?.invalidate(); discoveryTimer = nil
        discoveryBrowser?.stop(); discoveryBrowser?.delegate = nil; discoveryBrowser = nil
        receiverVisible = false; receiverPIN = ""
        disconnectTimer?.invalidate(); disconnectTimer = nil
        reader?.cancel(); reader = nil; socketFD = -1
        units.removeAll(); fragment = nil; timestamp = nil; sequence = nil; damaged = false
        sps = nil; pps = nil; format = nil; needKeyframe = true; announced = false
        layer.flushAndRemoveImage(); layer.isHidden = true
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

    private func packet(_ b:[UInt8]) {
        guard !stopping, b.count >= 12, b[0] >> 6 == 2, b[1] & 0x7F == 96 else { return }
        var offset = 12 + Int(b[0] & 0x0F)*4
        guard offset <= b.count else { return }
        if b[0] & 0x10 != 0 {
            guard offset+4 <= b.count else { return }
            offset += 4 + (Int(b[offset+2])<<8 | Int(b[offset+3]))*4
        }
        let end = b.count - (b[0] & 0x20 != 0 ? Int(b.last ?? 0) : 0)
        guard offset < end, end <= b.count else { return }
        let seq = UInt16(b[2])<<8 | UInt16(b[3])
        let ts = UInt32(b[4])<<24 | UInt32(b[5])<<16 | UInt32(b[6])<<8 | UInt32(b[7])
        if let old = timestamp, old != ts {
            if !units.isEmpty || fragment != nil { needKeyframe = true }
            units.removeAll(); fragment = nil; damaged = false
        }
        timestamp = ts
        if let previous = sequence, seq != previous &+ 1 {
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
        if !layer.isReadyForMoreMediaData { layer.flush(); needKeyframe = true; if !keyframe { return } }
        layer.enqueue(sample); needKeyframe = false; layer.isHidden = false
        if !announced {
            announced = true
            status?("Live screen — click the preview to capture input; use your exit shortcut to release.")
        }
    }
}
