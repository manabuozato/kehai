import Foundation
import CoreMediaIO
import CoreMedia
import CoreVideo
import Security
import os

let log = Logger(subsystem:"jp.manabuozato.White",category:"extension")
let team = ((Bundle.main.infoDictionary?["CMIOExtension"] as? [String:String])?["CMIOExtensionMachServiceName"] ?? "").split(separator:".").first.map(String.init) ?? ""
func signedWhite(_ pid: pid_t) -> Bool {
    guard pid > 0, team.count == 10, team.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
    var code: SecCode?
    var requirement: SecRequirement?
    let attributes = [kSecGuestAttributePid as String: NSNumber(value:pid),
                      kSecGuestAttributeDynamicCode as String: kCFBooleanTrue!] as CFDictionary
    let result = SecCodeCopyGuestWithAttributes(nil, attributes, [], &code)
    guard result == 0, let code else {
        log.notice("Cannot inspect input process: \(result,privacy:.public)")
        return false
    }
    let rule = "anchor apple generic and identifier \"jp.manabuozato.White\" and certificate leaf[subject.OU] = \"\(team)\""
    guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == 0, let requirement else { return false }
    let status = SecCodeCheckValidity(code, [], requirement)
    if status != 0 { log.notice("Dynamic check: \(status,privacy:.public)") }
    return status == 0
}

let duration = CMTime(value: 1, timescale: 30)
let video = try CMVideoFormatDescription(videoCodecType: .init(rawValue: kCVPixelFormatType_32BGRA), width: 1920, height: 1080)
let format = CMIOExtensionStreamFormat(formatDescription: video, maxFrameDuration: duration,
                                       minFrameDuration: duration, validFrameDurations: nil)

final class Port: NSObject, CMIOExtensionStreamSource {
    let input: Bool
    unowned let camera: Camera
    let formats = [format]
    private(set) var writer: CMIOExtensionClient?
    lazy var stream = CMIOExtensionStream(localizedName: input ? "kehai wo kese Input" : "kehai wo kese",
        streamID: UUID(uuidString: input ? "ECAB25BC-D2CB-444A-BD53-9916C4F19343" : "BD835E33-6546-46D7-85F8-3E32D18FC76C")!,
        direction: input ? .sink : .source, clockType: .hostTime, source: self)
    init(_ camera: Camera, input: Bool) { self.camera = camera; self.input = input }
    var availableProperties: Set<CMIOExtensionProperty> {
        var keys: Set<CMIOExtensionProperty> = [.streamActiveFormatIndex, .streamFrameDuration]
        if input { keys.formUnion([.streamSinkBufferQueueSize, .streamSinkBufferUnderrunCount, .streamSinkBuffersRequiredForStartup]) }
        return keys
    }
    func streamProperties(forProperties keys: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let p = CMIOExtensionStreamProperties(dictionary: [:])
        p.activeFormatIndex = 0
        p.frameDuration = duration
        if input { p.sinkBufferQueueSize = 2; p.sinkBuffersRequiredForStartup = 1; p.sinkBufferUnderrunCount = 0 }
        return p
    }
    func setStreamProperties(_ properties: CMIOExtensionStreamProperties) throws {}
    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        guard input else { return true }
        let id = client.signingID ?? ""
        let host = "jp.manabuozato.White"
        let verified = !team.isEmpty && [team + "." + host, team + ":" + host].contains(id) || signedWhite(client.pid)
        let available = stream.streamingClients.allSatisfy { $0.clientID == client.clientID }
        log.notice("Input verification pid=\(client.pid,privacy:.public) id=\(id,privacy:.public) verified=\(verified,privacy:.public) available=\(available,privacy:.public)")
        guard verified && available else { return false }
        writer = client
        return true
    }
    func startStream() throws { if !input { camera.start() } }
    func stopStream() throws { if input { writer = nil; camera.resetWriter() } else { camera.stop() } }
}

final class Provider: NSObject, CMIOExtensionProviderSource {
    lazy var service = CMIOExtensionProvider(source: self, clientQueue: .main)
    var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }
    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) {}
    func providerProperties(forProperties keys: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let p = CMIOExtensionProviderProperties(dictionary: [:])
        p.manufacturer = "kehai wo kese"
        return p
    }
    func setProviderProperties(_ properties: CMIOExtensionProviderProperties) throws {}
}

final class Camera: NSObject, CMIOExtensionDeviceSource {
    lazy var device = CMIOExtensionDevice(localizedName: "kehai wo kese", deviceID: UUID(uuidString: "63A24F27-A5DF-4F4F-91B7-AA2D0D3323E3")!, legacyDeviceID: nil, source: self)
    lazy var output = Port(self, input: false)
    lazy var input = Port(self, input: true)
    var availableProperties: Set<CMIOExtensionProperty> { [.deviceModel, .deviceTransportType] }
    func deviceProperties(forProperties keys: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let p = CMIOExtensionDeviceProperties(dictionary: [:])
        p.model = "kehai wo kese"
        p.transportType = 0x76697274
        return p
    }
    func setDeviceProperties(_ properties: CMIOExtensionDeviceProperties) throws {}
    private var timer: DispatchSourceTimer?
    private var generation = 0
    private var pending = false
    private var lastFrame: UInt64?
    private var opened = CMTime.invalid
    private var lastAccepted = CMTime.invalid
    fileprivate static func accepts(_ pts: CMTime, since start: CMTime, after previous: CMTime, now: CMTime) -> Bool {
        guard pts.isNumeric, start.isNumeric, pts >= start, pts <= now,
              !previous.isValid || pts > previous else { return false }
        return now - pts < CMTime(value: 1, timescale: 5)
    }
    fileprivate static func needsWhite(last: UInt64?, now: UInt64) -> Bool {
        guard let last else { return true }
        // Give a connected writer time to recover from a short scheduling gap.
        // Do not replay frames or relax the independent 200 ms input age limit.
        // A no-person frame is forwarded immediately. Disconnect clears lastFrame.
        return now < last || now - last >= 500_000_000
    }
    private var white: CVPixelBuffer?
    fileprivate func whiteBuffer() -> CVPixelBuffer? {
        if let white { return white }
        var pixel: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixel) == 0,
            let pixel, CVPixelBufferLockBaseAddress(pixel, []) == 0 else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        memset(CVPixelBufferGetBaseAddress(pixel), 255, CVPixelBufferGetDataSize(pixel))
        white = pixel
        return pixel
    }
    func start() {
        guard timer == nil else { return }
        opened = CMClockGetTime(CMClockGetHostTimeClock())
        let t = DispatchSource.makeTimerSource(queue: .main)
        timer = t
        t.setEventHandler { [weak self] in self?.tick() }
        t.schedule(deadline: .now(), repeating: .nanoseconds(33_333_333), leeway: .milliseconds(1))
        t.resume()
    }
    func resetWriter() {
        generation += 1
        pending = false
        lastFrame = nil
    }
    func stop() {
        resetWriter()
        timer?.cancel(); timer = nil
        opened = .invalid; lastAccepted = .invalid
        white = nil
    }
    private func tick() {
        let now = DispatchTime.now().uptimeNanoseconds
        if Self.needsWhite(last:lastFrame, now:now), let white = whiteBuffer() {
            var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
            var frame: CMSampleBuffer?
            if CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: white, formatDescription: video, sampleTiming: &timing, sampleBufferOut: &frame) == 0, let frame {
                output.stream.send(frame, discontinuity: [], hostTimeInNanoseconds: now)
            }
        }
        guard !pending, let writer = input.writer else { return }
        pending = true
        let epoch = generation
        input.stream.consumeSampleBuffer(from: writer) { [weak self] sample, sequence, flags, _, error in
            DispatchQueue.main.async {
                guard let self, epoch == self.generation else { return }
                self.pending = false
                guard let sample, error == nil else { return }
                let host = DispatchTime.now().uptimeNanoseconds
                self.input.stream.notifyScheduledOutputChanged(CMIOExtensionScheduledOutput(sequenceNumber: sequence, hostTimeInNanoseconds: host))
                guard let image = sample.imageBuffer, CVPixelBufferGetWidth(image) == 1920,
                      CVPixelBufferGetHeight(image) == 1080, CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA else { return }
                let clock = CMClockGetTime(CMClockGetHostTimeClock())
                guard Self.accepts(sample.presentationTimeStamp, since:self.opened, after:self.lastAccepted, now:clock) else { return }
                // Use the forwarding time for both timestamps, including after a white frame.
                var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: clock, decodeTimeStamp: .invalid)
                var frame: CMSampleBuffer?
                guard CMSampleBufferCreateReadyWithImageBuffer(allocator:nil, imageBuffer:image, formatDescription:video,
                    sampleTiming:&timing, sampleBufferOut:&frame) == 0, let frame else { return }
                if self.lastFrame == nil { log.notice("First frame forwarded") }
                self.lastFrame = host
                self.lastAccepted = sample.presentationTimeStamp
                self.output.stream.send(frame, discontinuity: flags, hostTimeInNanoseconds: host)
            }
        }
    }
}
let provider = Provider()
let camera = Camera()
try camera.device.addStream(camera.output.stream)
try camera.device.addStream(camera.input.stream)
try provider.service.addDevice(camera.device)
#if CAMERA_CHECK
precondition(camera.device.localizedName == "kehai wo kese")
precondition(camera.device.deviceID.uuidString == "63A24F27-A5DF-4F4F-91B7-AA2D0D3323E3")
precondition(camera.output.stream.direction == .source && camera.input.stream.direction == .sink)
precondition(video.dimensions.width == 1920 && video.dimensions.height == 1080)
let pixel = camera.whiteBuffer()!
func ms(_ value: Int64) -> CMTime { CMTime(value:value,timescale:1000) }
precondition(Camera.needsWhite(last:nil,now:0))
precondition(!Camera.needsWhite(last:0,now:199_999_999))
for gap: UInt64 in [200_000_000, 230_000_000, 433_000_000, 499_999_999] {
    precondition(!Camera.needsWhite(last:0, now:gap))
}
precondition(Camera.needsWhite(last:0,now:500_000_000))
precondition(Camera.needsWhite(last:99,now:98))
precondition(Camera.needsWhite(last:nil,now:123))
precondition(!Camera.accepts(ms(800),since:ms(0),after:.invalid,now:ms(1000)))
print("PASS transient delivery gaps, half-second timeout, clock reset and strict input age")
precondition(Camera.accepts(ms(999),since:ms(900),after:ms(950),now:ms(1000)))
for bad in [CMTime.invalid, .indefinite, ms(899), ms(950), ms(1001)] {
    precondition(!Camera.accepts(bad,since:ms(900),after:ms(950),now:ms(1000)))
}
precondition(!Camera.accepts(ms(700),since:ms(0),after:.invalid,now:ms(1000)))
precondition(!Camera.accepts(ms(990),since:ms(995),after:.invalid,now:ms(1000)))
print("PASS stale, invalid, duplicate, future and previous-session frames rejected")
precondition(CVPixelBufferLockBaseAddress(pixel, .readOnly) == 0)
let bytes = CVPixelBufferGetBaseAddress(pixel)!.assumingMemoryBound(to: UInt8.self)
for i in 0..<CVPixelBufferGetDataSize(pixel) { precondition(bytes[i] == 255) }
CVPixelBufferUnlockBaseAddress(pixel, .readOnly)
print("PASS kehai wo kese, source + sink, 1080p30, white fallback")
#else
CMIOExtensionProvider.startService(provider: provider.service)
dispatchMain()
#endif
