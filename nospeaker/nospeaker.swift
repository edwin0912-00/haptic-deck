// nospeaker · a90.com
//
// A MacBook's Force Touch trackpad has no speaker: the click you feel is faked by a small motor under the
// glass. This program drives that motor directly, through MultitouchSupport (a private macOS framework), and
// uses it to talk, sing, play a beat, and turn into an instrument under your finger.
//
//   nospeaker                      the show: about a minute and a half, in the terminal
//   nospeaker "any words"          say something
//   nospeaker --sweep              a rising tone from 100 Hz to 4 kHz
//   options                        --voice <name> (any voice from `say -v '?'`), --dark, --plain, --external
//
// How it talks: macOS's own voice (`say`) speaks the line into memory. Every 10 ms, linear prediction finds
// the voice's two strongest resonances (formants), its loudness and its pitch. The motor plays those two
// resonances as sine tones, restarted on every beat of the pitch, so they buzz like a voice. The motor is loud
// from about 100 Hz to 4 kHz, which covers the most important part of speech.
//
// Private API: MultitouchSupport is undocumented and may change with any macOS update. The motor is never
// driven past its normal maximum.

import AVFoundation
import CoreAudio
import Darwin
import IOKit
import IOKit.hid
import Foundation

// MARK: - Run state, keys, clock

var stopRequested = false
var skipRequested = false
var keyPressed = false
/// Leaving goes through the credits: the first Ctrl-C (or q, or esc) jumps there, the next one exits.
var jumpToCredits = false
var inCredits = false
func requestEnd() { if inCredits || jumpToCredits { stopRequested = true } else { jumpToCredits = true } }
func interrupted() -> Bool { stopRequested || skipRequested || jumpToCredits }

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
let ticksPerSecond = 1e9 * Double(timebase.denom) / Double(timebase.numer)
let t0 = mach_absolute_time()
func now() -> Double { Double(mach_absolute_time() - t0) / ticksPerSecond }
/// Waits for a moment on the clock: sleeps, and spins only for the last ~1.5 ms (keeps timing tight
/// without pinning a CPU core).
func waitUntil(_ t: UInt64) {
    let margin = UInt64(0.0015 * ticksPerSecond)
    while !stopRequested {
        let n = mach_absolute_time()
        if n >= t { return }
        if t - n > margin { usleep(useconds_t(Double(t - n - margin) / ticksPerSecond * 1e6)) }
    }
}
func pause(_ seconds: Double) {
    let end = now() + seconds
    while now() < end && !interrupted() { usleep(5000) }
}

/// Stops with a plain explanation: a headline, then what happened and what to do, indented.
func fail(_ message: String, headline: String = "nospeaker can't play on this Mac.", code: Int32 = 1) -> Never {
    restoreTerminal()
    let body = message.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }.joined(separator: "\n")
    FileHandle.standardError.write(("\n  " + headline + "\n\n" + body + "\n\n").data(using: .utf8)!)
    exit(code)
}
/// A mistake in how it was run: says what's wrong and points at --help.
func usageError(_ message: String) -> Never {
    fail(message + "\nSee nospeaker --help for the options.", headline: "nospeaker didn't understand that.", code: 64)
}

// MARK: - The haptic motor (MultitouchSupport, resolved at run time)

let mt = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
func sym<T>(_ name: String, _: T.Type) -> T? {
    guard let mt, let p = dlsym(mt, name) else { return nil }
    return unsafeBitCast(p, to: T.self)
}

typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
typealias GetID = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt64>) -> Int32
typealias IsBuiltIn = @convention(c) (UnsafeMutableRawPointer) -> Bool
typealias ActuatorCreate = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
typealias ActuatorOpen = @convention(c) (CFTypeRef) -> Int32
typealias ActuatorClose = @convention(c) (CFTypeRef) -> Int32
typealias ActuationCreate = @convention(c) (CFDictionary, Int32) -> UnsafeMutableRawPointer?
typealias ActuationPlay = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32, Float, Float) -> Int32
typealias FrameCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
typealias RegisterCallback = @convention(c) (UnsafeMutableRawPointer, FrameCallback) -> Void
typealias DeviceStart = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
typealias DeviceStop = @convention(c) (UnsafeMutableRawPointer) -> Void

let createList = sym("MTDeviceCreateList", CreateList.self)
let getID = sym("MTDeviceGetDeviceID", GetID.self)
let isBuiltIn = sym("MTDeviceIsBuiltIn", IsBuiltIn.self)
let actuatorCreate = sym("MTActuatorCreateFromDeviceID", ActuatorCreate.self)
let actuatorOpen = sym("MTActuatorOpen", ActuatorOpen.self)
let actuatorClose = sym("MTActuatorClose", ActuatorClose.self)
let actuationCreate = sym("MTActuationCreateFromDictionary", ActuationCreate.self)
let actuationPlay = sym("MTActuationActuate", ActuationPlay.self)
let registerCallback = sym("MTRegisterContactFrameCallback", RegisterCallback.self)
let deviceStart = sym("MTDeviceStart", DeviceStart.self)
let deviceStop = sym("MTDeviceStop", DeviceStop.self)

var deviceCount = 0
var motorDeviceID: UInt64 = 0
var motorBuiltIn = false
var deviceList: CFArray?
/// --external: play through an external Magic Trackpad instead of the built-in trackpad.
var preferExternal = false

/// The Mac's model identifier, like "MacBookPro18,3" or "Mac14,3".
func macModel() -> String {
    var size = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    var buf = [CChar](repeating: 0, count: max(1, size))
    sysctlbyname("hw.model", &buf, &size, nil, 0)
    return String(cString: buf)
}
let isLaptop = macModel().hasPrefix("MacBook") || IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery")) != 0

/// Explains, in plain words, why there's no trackpad to play, and what would fix it.
func noTrackpad(_ found: Bool) -> Never {
    let message: String
    if !found && !isLaptop {
        message = """
        This Mac doesn't have a built-in trackpad, and no trackpad is connected.
        Connect a Magic Trackpad (2 or newer, the ones with Force Touch) and run it again.
        """
    } else if !found {
        message = "No trackpad was found. Make sure the trackpad is on and connected, then run it again."
    } else {
        message = """
        Found a trackpad, but it doesn't have a haptic motor (Force Touch), so it can't make sound.
        It needs a MacBook from 2015 or later, or a Magic Trackpad 2 or newer.
        """
    }
    fail(message)
}

func openMotor() -> CFTypeRef {
    guard let createList, let getID, let actuatorCreate, let actuatorOpen, actuationCreate != nil, actuationPlay != nil else {
        fail("This version of macOS doesn't have the trackpad functions this needs. It was made for macOS 12 to 27.")
    }
    guard let list = createList()?.takeRetainedValue(), CFArrayGetCount(list) > 0 else { noTrackpad(false) }
    deviceList = list
    var ids: [(id: UInt64, builtIn: Bool)] = []
    for i in 0..<CFArrayGetCount(list) {
        guard let raw = CFArrayGetValueAtIndex(list, i) else { continue }
        let dev = UnsafeMutableRawPointer(mutating: raw)
        var id: UInt64 = 0
        if getID(dev, &id) == 0 { ids.append((id, isBuiltIn?(dev) ?? false)) }
    }
    deviceCount = ids.count
    // --external: play only through an external trackpad (a Magic Trackpad), never the built-in one.
    if preferExternal {
        for d in ids where !d.builtIn {
            if let ref = actuatorCreate(d.id)?.takeRetainedValue(), actuatorOpen(ref) == 0 {
                motorDeviceID = d.id
                motorBuiltIn = d.builtIn
                return ref
            }
        }
        fail("""
        --external was given, but no external trackpad was found.
        Turn on your Magic Trackpad (2 or newer, the ones with Force Touch), connect it, and run it again.
        """)
    }
    for d in ids.sorted(by: { $0.builtIn && !$1.builtIn }) {
        if let ref = actuatorCreate(d.id)?.takeRetainedValue(), actuatorOpen(ref) == 0 {
            motorDeviceID = d.id
            motorBuiltIn = d.builtIn
            return ref
        }
    }
    noTrackpad(true)
}

var motor: CFTypeRef?
var motorPointer: UnsafeMutableRawPointer?

/// Plays tones (Hz, relative strength) together for `ms` at overall `level` (0…1). Strengths are scaled to
/// add up to 1: past that is louder, but the driver starts stalling on long runs.
func play(_ tones: [(hz: Double, amp: Double)], ms: Double, level: Float) {
    guard let motorPointer, !tones.isEmpty else { return }
    let sum = max(tones.reduce(0) { $0 + $1.amp }, 0.0001)
    let shape: [String: Any] = [
        "BaseWaveform": ["Type": "Gaussian", "Amplitude": 0.0, "DurationMS": ms],
        "Tones": tones.map { ["Type": "Sine", "Amplitude": $0.amp / sum, "DurationMS": ms, "DelayMS": 0.0, "FrequencykHz": $0.hz / 1000] },
    ]
    guard let act = actuationCreate!(shape as CFDictionary, 0) else { return }
    _ = actuationPlay!(act, motorPointer, 0, min(1, max(0, level)), 0)
    Unmanaged<AnyObject>.fromOpaque(act).release()
    let first = tones[0].hz
    live {
        $0.actuations += 1; $0.hz = first; $0.level = Double(level); $0.lastPlay = now()
    }
}

// MARK: - The first line

/// Its first words: "Good afternoon. I'm your trackpad. I don't have a speaker. I've been meaning to say something."
/// The greeting follows the clock; the rest is the line.
func greetingLine() -> String {
    let hour = Calendar.current.component(.hour, from: Date())
    let hello = hour < 5 ? "You're up late." : hour < 12 ? "Good morning." : hour < 17 ? "Good afternoon." : hour < 22 ? "Good evening." : "You're up late."
    return "\(hello) I'm your trackpad. I don't have a speaker. I've been meaning to say something."
}

// MARK: - Speakers (are they muted? the proof)

/// True when the Mac's default output is muted or at zero volume; nil if it can't tell.
func speakersMuted() -> Bool? {
    var device = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                          mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr else { return nil }
    var known = false
    var muted: UInt32 = 0
    size = 4
    addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    if AudioObjectHasProperty(device, &addr), AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &muted) == noErr {
        known = true
        if muted != 0 { return true }
    }
    // Volume: the main element, else the first channel.
    for element in [kAudioObjectPropertyElementMain, 1] {
        var volume: Float32 = 1
        size = 4
        addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
        if AudioObjectHasProperty(device, &addr), AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &volume) == noErr {
            return volume < 0.001
        }
    }
    return known ? false : nil
}

// MARK: - Touch (for "play it")

struct Contact { var down = false; var x: Float = 0; var y: Float = 0; var size: Float = 0 }
var touchLock = os_unfair_lock()
var currentContact = Contact()
var contact: Contact {
    os_unfair_lock_lock(&touchLock); defer { os_unfair_lock_unlock(&touchLock) }
    return currentContact
}
let touchCallback: FrameCallback = { _, data, count, _, _ in
    var best = Contact()
    if let data, count > 0 {
        for i in 0..<Int(count) {
            let rec = data.advanced(by: i * 96)
            let state = rec.load(fromByteOffset: 20, as: Int32.self)
            guard (3...5).contains(state) else { continue }
            best = Contact(down: true, x: rec.load(fromByteOffset: 32, as: Float.self),
                           y: rec.load(fromByteOffset: 36, as: Float.self), size: rec.load(fromByteOffset: 48, as: Float.self))
        }
    }
    os_unfair_lock_lock(&touchLock); currentContact = best; os_unfair_lock_unlock(&touchLock)
    return 0
}
/// Only the trackpad whose motor we opened.
func touchDevices() -> [UnsafeMutableRawPointer] {
    guard let deviceList, let getID else { return [] }
    return (0..<CFArrayGetCount(deviceList)).compactMap { i -> UnsafeMutableRawPointer? in
        guard let raw = CFArrayGetValueAtIndex(deviceList, i) else { return nil }
        let dev = UnsafeMutableRawPointer(mutating: raw)
        var id: UInt64 = 0
        return getID(dev, &id) == 0 && id == motorDeviceID ? dev : nil
    }
}
let unregisterCallback = sym("MTUnregisterContactFrameCallback", RegisterCallback.self)
func startTouch() -> Bool {
    guard let registerCallback, let deviceStart else { return false }
    let devs = touchDevices()
    let quiet = !terminalTaken
    if quiet { silenceOthers() }
    for d in devs { registerCallback(d, touchCallback); deviceStart(d, 0) }
    if quiet { usleep(200_000); unsilence() }
    return !devs.isEmpty
}
func stopTouch() {
    for d in touchDevices() {
        unregisterCallback?(d, touchCallback)
        deviceStop?(d)
    }
}

// MARK: - Speech analysis

struct Frame {
    var formants: [Double] = [500, 1500, 2500]
    var amps: [Double] = [1, 0.5, 0.25]
    var level: Float = 0
    var voiced = false
    var f0 = 110.0
}
let hop = 0.010
let sampleRate = 16000.0
var voiceName: String?

/// True if `say` has a voice by this name. (`say` quietly falls back to the default voice for unknown names.)
func voiceExists(_ name: String) -> Bool {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    p.arguments = ["-v", "?"]
    p.standardOutput = pipe
    guard (try? p.run()) != nil else { return true }   // can't check: let `say` decide
    let list = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    p.waitUntilExit()
    let wanted = name.lowercased()
    return list.split(separator: "\n").contains { line in
        let l = line.lowercased()
        return l.hasPrefix(wanted + " ") || l.hasPrefix(wanted + "\t")
    }
}

func render(_ text: String) -> [Frame] {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("nospeaker-\(getpid()).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    p.arguments = ["-o", url.path, "--file-format=WAVE", "--data-format=LEF32@16000"] + (voiceName.map { ["-v", $0] } ?? []) + [text]
    do { try p.run() } catch { fail("It couldn't run macOS's voice (/usr/bin/say), which it needs to talk.") }
    p.waitUntilExit()
    guard p.terminationStatus == 0, let file = try? AVAudioFile(forReading: url),
          let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
          (try? file.read(into: buf)) != nil, let ch = buf.floatChannelData?[0] else {
        if let voiceName {
            fail("There's no voice called \"\(voiceName)\" on this Mac.\nList the voices you have with: say -v '?'", headline: "nospeaker can't use that voice.")
        }
        fail("macOS's voice (say) couldn't speak that line.", headline: "nospeaker couldn't prepare its voice.")
    }
    var f = analyse(Array(UnsafeBufferPointer(start: ch, count: Int(buf.frameLength))))
    while let first = f.first, first.level == 0 { f.removeFirst() }
    while let last = f.last, last.level == 0 { f.removeLast() }
    return f
}

func lpc(_ x: [Double], order p: Int) -> ([Double], Double) {
    var r = [Double](repeating: 0, count: p + 1)
    for k in 0...p { var s = 0.0; for i in k..<x.count { s += x[i] * x[i - k] }; r[k] = s }
    var a = [Double](repeating: 0, count: p + 1); a[0] = 1
    guard r[0] > 1e-12 else { return (a, 0) }
    r[0] *= 1.0001
    var e = r[0]
    for i in 1...p {
        var acc = r[i]
        for j in 1..<i { acc += a[j] * r[i - j] }
        let k = -acc / e
        var na = a
        for j in 1..<i { na[j] = a[j] + k * a[i - j] }
        na[i] = k
        a = na
        e *= 1 - k * k
    }
    return (a, e)
}

struct C {
    var re: Double, im: Double
    static func + (l: C, r: C) -> C { C(re: l.re + r.re, im: l.im + r.im) }
    static func - (l: C, r: C) -> C { C(re: l.re - r.re, im: l.im - r.im) }
    static func * (l: C, r: C) -> C { C(re: l.re * r.re - l.im * r.im, im: l.re * r.im + l.im * r.re) }
    static func / (l: C, r: C) -> C {
        let d = r.re * r.re + r.im * r.im
        return C(re: (l.re * r.re + l.im * r.im) / d, im: (l.im * r.re - l.re * r.im) / d)
    }
}

func roots(_ a: [Double]) -> [C] {
    let p = a.count - 1
    var z = (0..<p).map { k -> C in
        let ang = 2 * Double.pi * Double(k) / Double(p) + 0.4
        return C(re: 0.9 * cos(ang), im: 0.9 * sin(ang))
    }
    func poly(_ x: C) -> C { var s = C(re: 1, im: 0); for k in 1...p { s = s * x + C(re: a[k], im: 0) }; return s }
    for _ in 0..<300 {
        var moved = 0.0
        for i in 0..<p {
            var d = C(re: 1, im: 0)
            for j in 0..<p where j != i { d = d * (z[i] - z[j]) }
            if d.re == 0 && d.im == 0 { d = C(re: 1e-12, im: 0) }
            let step = poly(z[i]) / d
            z[i] = z[i] - step
            moved = max(moved, abs(step.re) + abs(step.im))
        }
        if moved < 1e-10 { break }
    }
    return z
}

func analyse(_ x: [Float]) -> [Frame] {
    let win = Int(0.025 * sampleRate), hopN = Int(hop * sampleRate), order = 18
    let hamming = (0..<win).map { 0.54 - 0.46 * cos(2 * .pi * Double($0) / Double(win - 1)) }
    var frames: [Frame] = [], rmsList: [Double] = []
    var prev = Frame()
    var i = 0
    while i + win <= x.count {
        let seg = (0..<win).map { Double(x[i + $0]) }
        rmsList.append(sqrt(seg.reduce(0) { $0 + $1 * $1 } / Double(win)))
        var f = prev
        var zc = 0
        for k in 1..<win where (seg[k] >= 0) != (seg[k - 1] >= 0) { zc += 1 }
        var bestLag = 0, bestR = 0.0
        for lag in Int(sampleRate / 300)...Int(sampleRate / 70) where lag < win - 40 {
            var s = 0.0, ea = 0.0, eb = 0.0
            for k in 0..<(win - lag) { s += seg[k] * seg[k + lag]; ea += seg[k] * seg[k]; eb += seg[k + lag] * seg[k + lag] }
            let r = s / max(sqrt(ea * eb), 1e-12)
            if r > bestR { bestR = r; bestLag = lag }
        }
        f.voiced = bestR > 0.35 && Double(zc) / Double(win) < 0.22
        if f.voiced, bestLag > 0 { f.f0 = sampleRate / Double(bestLag) }
        var pe = [Double](repeating: 0, count: win)
        for k in 0..<win { pe[k] = (seg[k] - 0.97 * (k > 0 ? seg[k - 1] : 0)) * hamming[k] }
        let (a, err) = lpc(pe, order: order)
        var cands: [Double] = []
        if err > 0 {
            for z in roots(a) where z.im > 0 {
                let hz = atan2(z.im, z.re) * sampleRate / (2 * .pi)
                let bw = -log(max(1e-9, sqrt(z.re * z.re + z.im * z.im))) * sampleRate / .pi
                if hz > 150, hz < 4200, bw < 500 { cands.append(hz) }
            }
        }
        func pick(_ lo: Double, _ hi: Double, near: Double) -> Double? {
            cands.filter { $0 >= lo && $0 <= hi }.min { abs($0 - near) < abs($1 - near) }
        }
        if let f1 = pick(200, 1000, near: prev.formants[0]) { f.formants[0] = f1 }
        if let f2 = pick(max(f.formants[0] + 200, 650), 2700, near: prev.formants[1]) { f.formants[1] = f2 }
        if let f3 = pick(max(f.formants[1] + 300, 1700), 3900, near: prev.formants[2]) { f.formants[2] = f3 }
        if err > 0 {
            f.amps = f.formants.map { hz in
                let w = 2 * Double.pi * hz / sampleRate
                var re = 0.0, im = 0.0
                for k in 0...order { re += a[k] * cos(w * Double(k)); im -= a[k] * sin(w * Double(k)) }
                return 1 / max(sqrt(re * re + im * im), 1e-6)
            }
        }
        frames.append(f)
        prev = f
        i += hopN
    }
    let peak = rmsList.max() ?? 1
    for k in frames.indices {
        let rel = rmsList[k] / max(peak, 1e-9)
        frames[k].level = rel < 0.02 ? 0 : Float(min(1, pow(rel, 0.45)))
        if frames[k].level == 0 { frames[k].voiced = false }
    }
    func median(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
    let raw = frames
    for k in frames.indices {
        let lo = max(0, k - 2), hi = min(frames.count - 1, k + 2)
        for j in 0..<3 { frames[k].formants[j] = median((lo...hi).map { raw[$0].formants[j] }) }
        frames[k].f0 = min(250, max(70, median((lo...hi).map { raw[$0].f0 })))
    }
    return frames
}

/// A voiced frame as two tones, F1 and F2. Two rather than three: in a blind test two were clearer, and louder,
/// because the motor's strength is split fewer ways.
func voiceTones(_ f: Frame) -> [(hz: Double, amp: Double)] {
    let w = [f.amps[0], f.amps[1] * 1.8]
    let sum = max(w[0] + w[1], 1e-9)
    return [(f.formants[0], w[0] / sum), (f.formants[1], w[1] / sum)]
}

// MARK: - Live state shared with the screen

enum Scene { case intro, heart, sweep, talk, sing, beat, rap, yourTurn, touch, say, outro }

struct LiveState {
    var scene: Scene = .intro
    var part = 1
    var partName = "LOADING"
    var hz = 0.0, level = 0.0, lastPlay = -9.0
    var f0 = 0.0, f1 = 0.0, f2 = 0.0
    var caption = "", captionStart = 0.0, captionDur = 1.0
    var kick = -9.0, snare = -9.0, hat = -9.0
    var step = -1, bar = 0, bars = 4, bpm = 92.0
    var noteRow = -1, noteName = ""
    var touchSeen = false, touchDown = false, touchX = 0.5, touchY = 0.5, touchEnds = 0.0, touchWaitUntil = 0.0, touchMissed = false
    var waitingForKey = false
    var followOpenedAt = -9.0
    // Say anything: what's being typed, and where it is (typing, preparing, speaking).
    var inputActive = false, inputText = "", inputSubmitted = false, inputDone = false
    var sayStatus = "typing", sayCount = 0
    var muted: Bool? = nil
    var actuations = 0
    var started = 0.0
    var stepDone = 0, stepTotal = 0
}
let liveLock = NSLock()
var liveState = LiveState()
func live(_ f: (inout LiveState) -> Void) { liveLock.lock(); f(&liveState); liveLock.unlock() }
func snapshot() -> LiveState { liveLock.lock(); defer { liveLock.unlock() }; return liveState }

let partCount = 10
/// Moves the show to a new part: what the screen draws, and the part number and name in the status bar.
func enter(_ scene: Scene, _ part: Int, _ name: String) {
    skipRequested = false
    live { $0.scene = scene; $0.part = part; $0.partName = name }
}
func caption(_ text: String, seconds: Double) { live { $0.caption = text; $0.captionStart = now(); $0.captionDur = seconds } }

// MARK: - Notes

func hz(_ note: String) -> Double {
    let names: [String: Int] = ["C": -9, "C#": -8, "D": -7, "D#": -6, "E": -5, "F": -4, "F#": -3, "G": -2, "G#": -1, "A": 0, "A#": 1, "B": 2]
    guard let octave = Int(String(note.last!)), let semi = names[String(note.dropLast())] else { return 440 }
    return 440 * pow(2, Double(semi + (octave - 4) * 12) / 12)
}

// MARK: - The show's parts (sound)

/// A felt-and-heard thump: a fast pitch dive.
func thump(_ amp: Double) {
    let start = mach_absolute_time()
    var t = 0.0
    while t < 0.11 && !stopRequested {
        let f = 120 + 780 * exp(-t / 0.02)
        let seg = 1 / f
        play([(f, 1)], ms: seg * 1000, level: Float(amp * exp(-t / 0.05)))
        t += seg
        waitUntil(start + UInt64(t * ticksPerSecond))
    }
}

func heartbeat() {
    for _ in 0..<2 where !interrupted() {
        thump(1); pause(0.17); thump(0.7); pause(0.75)
    }
}

func sweep(seconds: Double = 6) {
    let start = mach_absolute_time()
    var t = 0.0
    while t < seconds && !interrupted() {
        let f = 100 * pow(40, t / seconds)
        let seg = max(1, (0.02 * f).rounded()) / f
        play([(f, 1)], ms: seg * 1000, level: 1)
        t += seg
        waitUntil(start + UInt64(t * ticksPerSecond))
    }
}

func talk(_ frames: [Frame], text: String) {
    guard !frames.isEmpty else { return }
    let total = Double(frames.count) * hop
    caption(text, seconds: total)
    let start = mach_absolute_time()
    var t = 0.0
    while t < total && !interrupted() {
        let f = frames[min(frames.count - 1, Int(t / hop))]
        var step = 0.005
        if f.level > 0 {
            if f.voiced {
                step = 1 / f.f0
                play(voiceTones(f), ms: step * 1000, level: f.level)
                live { $0.f0 = f.f0; $0.f1 = f.formants[0]; $0.f2 = f.formants[1] }
            } else {
                step = 0.004
                play((0..<3).map { _ in (Double.random(in: 2700...4300), 1.0) }, ms: step * 1000, level: f.level * 0.7)
            }
        }
        t += step
        waitUntil(start + UInt64(t * ticksPerSecond))
    }
    live { $0.f0 = 0; $0.f1 = 0; $0.f2 = 0 }
}

/// An original hook in the motor's loudest, cleanest octave, with scoops, glides and vibrato.
let rollNotes = ["C7", "A6", "G6", "E6", "C6", "A5"]
func sing() {
    let beat = 60.0 / 112
    let melody: [(String, Double)] = [("E6", 0.5), ("G6", 0.5), ("A6", 1), ("G6", 0.5), ("E6", 0.5), ("C6", 1),
                                      ("E6", 0.5), ("G6", 0.5), ("A6", 0.5), ("C7", 0.5), ("A6", 1), ("G6", 1),
                                      ("E6", 0.5), ("C6", 0.5), ("A5", 1), ("C6", 0.5), ("E6", 0.5), ("A6", 2.5)]
    let phraseEnds: Set<Int> = [5, 11, 17]
    var previous: Double?
    let start = mach_absolute_time()
    var t = 0.0, at = 0.0
    for (i, (name, beats)) in melody.enumerated() {
        if interrupted() { break }
        let target = hz(name), length = beats * beat
        let sounding = phraseEnds.contains(i) ? length * 0.86 : length
        live { $0.noteRow = rollNotes.firstIndex(of: name) ?? -1; $0.noteName = name }
        let from = previous
        while t < at + sounding && !interrupted() {
            let age = t - at
            var f = target
            if let from, age < 0.045 { f = from * pow(target / from, age / 0.045) }
            else if from == nil, age < 0.04 { f = target * pow(2, -0.6 * (1 - age / 0.04) / 12) }
            if age > 0.2 { f *= pow(2, min(1, (age - 0.2) / 0.25) * 0.22 * sin(2 * .pi * 5.8 * age) / 12) }
            var level = age < 0.015 ? 0.6 + 0.4 * age / 0.015 : 1.0
            if i == melody.count - 1 { level *= max(0, 1 - age / length) }
            let seg = max(1, ((age < 0.06 ? 0.02 : 0.045) * f).rounded()) / f
            play([(f, 1)], ms: min(seg, at + sounding - t + 0.004) * 1000, level: Float(level))
            t += seg
            waitUntil(start + UInt64(t * ticksPerSecond))
        }
        previous = phraseEnds.contains(i) ? nil : target
        live { $0.noteRow = -1 }
        at += length
        if t < at { t = at; waitUntil(start + UInt64(t * ticksPerSecond)) }
    }
}

/// Plays Wagner's Ride of the Valkyries motif in the trackpad's loudest, cleanest range.
func valkyries() {
    let eighth = 0.21
    let notes: [(String, Double)] = [
        ("F#5", 0.5),
        ("B5", 1.5), ("F#5", 0.5), ("B5", 1.0), ("D6", 3.0), ("B5", 2.5),
        ("B5", 0.5),
        ("D6", 1.5), ("B5", 0.5), ("D6", 1.0), ("F#6", 3.0), ("D6", 2.5),
        ("D6", 0.5),
        ("F#6", 1.5), ("D6", 0.5), ("F#6", 1.0), ("A6", 3.0), ("D6", 2.5),
        ("D6", 0.5),
        ("G6", 1.5), ("D6", 0.5), ("G6", 1.0), ("B6", 2.5), ("F#6", 0.5),
        ("D6", 1.5), ("B5", 0.5), ("D6", 1.0), ("F#6", 2.5),
        ("F#5", 0.5),
        ("B5", 1.5), ("F#5", 0.5), ("B5", 1.0), ("D6", 3.0), ("B5", 2.5),
        ("B5", 0.5),
        ("D6", 1.5), ("B5", 0.5), ("D6", 1.0), ("F#6", 3.0), ("D6", 2.5),
        ("D6", 0.5),
        ("F#6", 1.5), ("D6", 0.5), ("F#6", 1.0), ("A6", 3.0), ("F#6", 2.0), ("B5", 4.0)
    ]
    let start = mach_absolute_time()
    var t = 0.0, at = 0.0
    for (i, (name, eighths)) in notes.enumerated() {
        if interrupted() { break }
        let f = hz(name)
        let length = eighths * eighth
        let gap = min(0.028, length * 0.16)
        let sounding = max(0.02, length - gap)
        while t < at + sounding && !interrupted() {
            let age = t - at
            var level = age < 0.01 ? 0.75 + 0.25 * age / 0.01 : 1.0
            if i == notes.count - 1 { level *= max(0, 1 - age / length) }
            let seg = max(1, (0.04 * f).rounded()) / f
            play([(f, 1)], ms: min(seg, at + sounding - t + 0.004) * 1000, level: Float(level))
            t += seg
            waitUntil(start + UInt64(t * ticksPerSecond))
        }
        at += length
        if t < at { t = at; waitUntil(start + UInt64(t * ticksPerSecond)) }
    }
}

/// Plays a sequence of sci-fi computer / mainframe / telemetry sounds on the trackpad motor.
func scifi() {
    func chirp(_ f0: Double, _ f1: Double, dur: Double, harmonic: Double = 0, level: Float = 1.0) {
        let start = mach_absolute_time()
        var t = 0.0
        let step = 0.014
        while t < dur && !interrupted() {
            let u = t / dur
            let f = f0 * pow(f1 / f0, u)
            let env = Float(min(1, u * 8) * (1 - pow(u, 2.2) * 0.35))
            var tones: [(Double, Double)] = [(f, 1.0)]
            if harmonic > 0 { tones.append((f * harmonic, 0.45)) }
            play(tones, ms: step * 1000 * 1.15, level: level * env)
            t += step
            waitUntil(start + UInt64(t * ticksPerSecond))
        }
    }
    func beep(_ hz1: Double, _ hz2: Double? = nil, dur: Double, level: Float = 1.0) {
        var tones: [(Double, Double)] = [(hz1, 1.0)]
        if let hz2 { tones.append((hz2, 0.55)) }
        let start = mach_absolute_time()
        var t = 0.0
        while t < dur && !interrupted() {
            let chunk = min(0.035, dur - t)
            let env = Float(1.0 - 0.3 * (t / dur))
            play(tones, ms: max(12, chunk * 1000 * 1.1), level: level * env)
            t += max(0.012, chunk)
            waitUntil(start + UInt64(t * ticksPerSecond))
        }
    }

    // 1. Starship terminal boot chime (LCARS-style)
    print("  [1/6] Terminal boot…")
    for f in [660.0, 880.0, 1320.0, 1760.0] where !interrupted() {
        beep(f, f * 1.5, dur: 0.085, level: 0.95); pause(0.025)
    }
    pause(0.25)

    // 2. Mainframe data stream (rapid Nostromo / Alien terminal telemetry)
    print("  [2/6] Data processing stream…")
    let pool = [784.0, 932.0, 1046.0, 1175.0, 1397.0, 1568.0, 1865.0, 2093.0, 2349.0]
    for i in 0..<26 where !interrupted() {
        let f = pool[(i * 7 + (i % 3) * 5) % pool.count]
        let f2 = (i % 4 == 0) ? f * 1.25 : nil
        beep(f, f2, dur: i % 5 == 0 ? 0.065 : 0.032, level: 0.95)
        pause(i % 6 == 0 ? 0.055 : 0.016)
    }
    pause(0.25)

    // 3. Space modem / FSK telemetry burst
    print("  [3/6] Subspace telemetry handshake…")
    chirp(900, 2400, dur: 0.22, harmonic: 1.5, level: 0.95)
    for i in 0..<18 where !interrupted() {
        beep(i % 2 == 0 ? 1200 : 2150, i % 3 == 0 ? 1650 : nil, dur: 0.028, level: 0.95)
        pause(0.008)
    }
    chirp(2200, 1100, dur: 0.16, level: 0.9)
    pause(0.25)

    // 4. Droid / AI chirp warble
    print("  [4/6] Droid chirps…")
    chirp(850, 2100, dur: 0.14, harmonic: 1.414, level: 1.0); pause(0.03)
    chirp(2200, 950, dur: 0.11, level: 0.95); pause(0.03)
    chirp(1100, 1950, dur: 0.09, harmonic: 2.0, level: 0.95); pause(0.02)
    chirp(1400, 2600, dur: 0.18, level: 1.0)
    pause(0.25)

    // 5. Radar ping & target lock
    print("  [5/6] Scanner ping & lock…")
    for _ in 0..<2 where !interrupted() {
        beep(1568, 2349, dur: 0.16, level: 1.0); pause(0.32)
    }
    for f in [1319.0, 1760.0, 2349.0] where !interrupted() {
        beep(f, dur: 0.05, level: 1.0); pause(0.035)
    }
    pause(0.25)

    // 6. Reactor / hyperdrive spool up + confirm
    print("  [6/6] Hyperdrive spool…")
    chirp(160, 2700, dur: 1.1, harmonic: 1.5, level: 1.0)
    pause(0.06)
    beep(1047, 1568, dur: 0.12, level: 1.0); pause(0.03)
    beep(1568, 2093, dur: 0.24, level: 1.0)
}

/// Plays low-frequency, gritty mechanical sci-fi PC sounds ("крх-крх" crunch, sub-bass seeks, low telemetry).
func scifiLow() {
    func crunch(_ f0: Double, _ f1: Double, dur: Double, level: Float = 1.0) {
        let start = mach_absolute_time()
        var t = 0.0
        let step = 0.016
        while t < dur && !interrupted() {
            let u = t / dur
            let f = f0 * pow(f1 / f0, u)
            // Dissonant low pair creates rough mechanical beating ("крх")
            play([(f, 1.0), (f * 1.37, 0.7)], ms: step * 1000 * 1.1, level: level)
            t += step
            waitUntil(start + UInt64(t * ticksPerSecond))
        }
    }
    func tick(_ f: Double, ms: Double = 18, level: Float = 1.0) {
        play([(f, 1.0), (f * 1.49, 0.65)], ms: ms, level: level)
        pause(ms / 1000.0)
    }

    // 1. Deep cold-boot growl
    print("  [1/5] Deep cold-boot growl…")
    crunch(65, 145, dur: 0.45, level: 1.0)
    pause(0.18)

    // 2. Heavy data-drive seek crunch ("крх-крх-крх")
    print("  [2/5] Low drive-seek crunch (крх-крх)…")
    let seekFreqs = [72.0, 98.0, 115.0, 84.0, 138.0, 68.0, 165.0, 92.0, 125.0, 78.0]
    for burst in 0..<4 where !interrupted() {
        let count = 4 + (burst % 3) * 2
        for i in 0..<count where !interrupted() {
            let f = seekFreqs[(burst * 5 + i * 3) % seekFreqs.count]
            tick(f, ms: i % 2 == 0 ? 19 : 26, level: 1.0)
            pause(i % 3 == 0 ? 0.032 : 0.014)
        }
        pause(0.16)
    }

    // 3. Sub-bass telemetry rattle
    print("  [3/5] Sub-bass telemetry rattle…")
    for i in 0..<18 where !interrupted() {
        let f = (i % 2 == 0) ? 82.0 : 132.0
        play([(f, 1.0), (f * 1.28, 0.75)], ms: 34, level: 1.0)
        pause(i % 4 == 0 ? 0.048 : 0.022)
    }
    pause(0.2)

    // 4. Geiger / anomaly clicks
    print("  [4/5] Low anomaly clicks…")
    let gaps = [0.09, 0.04, 0.03, 0.14, 0.025, 0.025, 0.06, 0.02, 0.02, 0.02, 0.11, 0.04, 0.03]
    for (i, g) in gaps.enumerated() where !interrupted() {
        tick(95 + Double((i * 19) % 70), ms: 15, level: 1.0)
        pause(g)
    }
    pause(0.2)

    // 5. Reactor bass sweep + triple thump lock
    print("  [5/5] Reactor bass lock…")
    crunch(190, 58, dur: 0.75, level: 1.0)
    pause(0.1)
    for _ in 0..<3 where !interrupted() {
        thump(1.0); pause(0.08)
    }
}

/// Engine profile for physically accurate multi-cylinder crank-angle synthesis.
struct EngineProfile {
    let id: String
    let firingDeg: [Double]
    let lopeAmp: [Double]
    let lopeTiming: [Double]
    let pitchScale: Double
    let maxRpm: Double
    let h2: Double
    let h3Base: Double
    let h3Gas: Double
    let turboWhistle: Double
    let roughnessFloor: Double
}

let engineProfiles: [String: EngineProfile] = [
    "muscle-v8": EngineProfile(
        id: "muscle-v8",
        firingDeg: [0, 90, 180, 270, 360, 450, 540, 630],
        lopeAmp: [1.00, 0.52, 0.90, 0.42, 0.96, 0.56, 0.84, 0.46],
        lopeTiming: [0.84, 1.16, 0.82, 1.18, 0.86, 1.14, 0.84, 1.16],
        pitchScale: 1.0, maxRpm: 5800, h2: 0.72, h3Base: 0.30, h3Gas: 0.70, turboWhistle: 0.0, roughnessFloor: 0.18
    ),
    "bmw-b48": EngineProfile(
        id: "bmw-b48",
        firingDeg: [0, 180, 360, 540],
        lopeAmp: [1.00, 0.94, 0.98, 0.93],
        lopeTiming: [1.0, 1.0, 1.0, 1.0],
        pitchScale: 1.15, maxRpm: 6800, h2: 0.55, h3Base: 0.20, h3Gas: 0.55, turboWhistle: 0.28, roughnessFloor: 0.05
    ),
    "v4-90": EngineProfile(
        id: "v4-90",
        firingDeg: [0, 180, 270, 450],
        lopeAmp: [1.00, 0.82, 0.95, 0.78],
        lopeTiming: [1.0, 1.0, 1.0, 1.0],
        pitchScale: 1.12, maxRpm: 7800, h2: 0.65, h3Base: 0.28, h3Gas: 0.62, turboWhistle: 0.0, roughnessFloor: 0.20
    ),
    "boxer-h4": EngineProfile(
        id: "boxer-h4",
        firingDeg: [0, 180, 360, 540],
        lopeAmp: [1.00, 0.60, 0.96, 0.56],
        lopeTiming: [0.91, 1.09, 0.91, 1.09],
        pitchScale: 0.96, maxRpm: 7000, h2: 0.75, h3Base: 0.34, h3Gas: 0.65, turboWhistle: 0.15, roughnessFloor: 0.25
    ),
    "audi-i5": EngineProfile(
        id: "audi-i5",
        firingDeg: [0, 144, 288, 432, 576],
        lopeAmp: [1.00, 0.86, 0.94, 0.82, 0.92],
        lopeTiming: [0.97, 1.03, 0.98, 1.02, 1.00],
        pitchScale: 1.22, maxRpm: 7400, h2: 0.62, h3Base: 0.38, h3Gas: 0.75, turboWhistle: 0.22, roughnessFloor: 0.12
    ),
    "vw-vr5": EngineProfile(
        id: "vw-vr5",
        firingDeg: [0, 129, 288, 417, 576],
        lopeAmp: [1.00, 0.84, 0.94, 0.80, 0.92],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0],
        pitchScale: 1.12, maxRpm: 6600, h2: 0.64, h3Base: 0.32, h3Gas: 0.64, turboWhistle: 0.0, roughnessFloor: 0.15
    ),
    "v6-60": EngineProfile(
        id: "v6-60",
        firingDeg: [0, 120, 240, 360, 480, 600],
        lopeAmp: [1.00, 0.92, 0.97, 0.91, 0.96, 0.93],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        pitchScale: 1.20, maxRpm: 7400, h2: 0.58, h3Base: 0.34, h3Gas: 0.68, turboWhistle: 0.0, roughnessFloor: 0.06
    ),
    "v6-90-odd": EngineProfile(
        id: "v6-90-odd",
        firingDeg: [0, 90, 240, 330, 480, 570],
        lopeAmp: [1.00, 0.74, 0.96, 0.70, 0.94, 0.72],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        pitchScale: 1.04, maxRpm: 6400, h2: 0.68, h3Base: 0.30, h3Gas: 0.62, turboWhistle: 0.0, roughnessFloor: 0.22
    ),
    "bmw-i6": EngineProfile(
        id: "bmw-i6",
        firingDeg: [0, 120, 240, 360, 480, 600],
        lopeAmp: [1.00, 0.97, 0.99, 0.96, 0.99, 0.97],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        pitchScale: 1.26, maxRpm: 7500, h2: 0.52, h3Base: 0.26, h3Gas: 0.72, turboWhistle: 0.20, roughnessFloor: 0.04
    ),
    "rotary-13b": EngineProfile(
        id: "rotary-13b",
        firingDeg: [0, 120, 240],
        lopeAmp: [1.00, 0.42, 0.88],
        lopeTiming: [0.82, 1.22, 0.96],
        pitchScale: 1.48, maxRpm: 9000, h2: 0.80, h3Base: 0.45, h3Gas: 0.85, turboWhistle: 0.14, roughnessFloor: 0.08
    ),
    "flat-v8": EngineProfile(
        id: "flat-v8",
        firingDeg: [0, 90, 180, 270, 360, 450, 540, 630],
        lopeAmp: [1.00, 0.96, 0.98, 0.95, 0.99, 0.96, 0.98, 0.95],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        pitchScale: 1.38, maxRpm: 8800, h2: 0.60, h3Base: 0.42, h3Gas: 0.86, turboWhistle: 0.0, roughnessFloor: 0.05
    ),
    "audi-a8-v8": EngineProfile(
        id: "audi-a8-v8",
        firingDeg: [0, 90, 180, 270, 360, 450, 540, 630],
        lopeAmp: [1.00, 0.82, 0.96, 0.78, 0.98, 0.84, 0.94, 0.80],
        lopeTiming: [0.95, 1.05, 0.94, 1.06, 0.95, 1.05, 0.94, 1.06],
        pitchScale: 1.02, maxRpm: 6500, h2: 0.62, h3Base: 0.22, h3Gas: 0.56, turboWhistle: 0.16, roughnessFloor: 0.10
    ),
    "vw-w8": EngineProfile(
        id: "vw-w8",
        firingDeg: [0, 75, 180, 255, 360, 435, 540, 615],
        lopeAmp: [1.00, 0.86, 0.96, 0.84, 0.98, 0.86, 0.95, 0.82],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        pitchScale: 1.15, maxRpm: 6800, h2: 0.60, h3Base: 0.30, h3Gas: 0.65, turboWhistle: 0.0, roughnessFloor: 0.10
    ),
    "gallardo-1": EngineProfile(
        id: "gallardo-1",
        firingDeg: [0, 72, 144, 216, 288, 360, 432, 504, 576, 648],
        lopeAmp: [1.00, 0.95, 0.98, 0.94, 0.99, 0.95, 0.98, 0.94, 0.97, 0.95],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        pitchScale: 1.44, maxRpm: 8400, h2: 0.56, h3Base: 0.46, h3Gas: 0.90, turboWhistle: 0.0, roughnessFloor: 0.04
    ),
    "gallardo-2": EngineProfile(
        id: "gallardo-2",
        firingDeg: [0, 54, 144, 198, 288, 342, 432, 486, 576, 630],
        lopeAmp: [1.00, 0.80, 0.96, 0.78, 0.98, 0.82, 0.95, 0.78, 0.97, 0.80],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        pitchScale: 1.36, maxRpm: 8600, h2: 0.64, h3Base: 0.42, h3Gas: 0.88, turboWhistle: 0.0, roughnessFloor: 0.12
    ),
    "audi-s8-v10": EngineProfile(
        id: "audi-s8-v10",
        firingDeg: [0, 54, 144, 198, 288, 342, 432, 486, 576, 630],
        lopeAmp: [1.00, 0.76, 0.95, 0.74, 0.97, 0.78, 0.94, 0.75, 0.96, 0.77],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        pitchScale: 1.18, maxRpm: 7200, h2: 0.72, h3Base: 0.34, h3Gas: 0.72, turboWhistle: 0.0, roughnessFloor: 0.12
    ),
    "viper-v10": EngineProfile(
        id: "viper-v10",
        firingDeg: [0, 54, 144, 198, 288, 342, 432, 486, 576, 630],
        lopeAmp: [1.00, 0.62, 0.92, 0.58, 0.96, 0.64, 0.90, 0.58, 0.94, 0.62],
        lopeTiming: [0.94, 1.06, 0.94, 1.06, 0.95, 1.05, 0.94, 1.06, 0.95, 1.05],
        pitchScale: 0.84, maxRpm: 6200, h2: 0.78, h3Base: 0.32, h3Gas: 0.68, turboWhistle: 0.0, roughnessFloor: 0.22
    ),
    "audi-a8-w12": EngineProfile(
        id: "audi-a8-w12",
        firingDeg: [0, 52.5, 120, 172.5, 240, 292.5, 360, 412.5, 480, 532.5, 600, 652.5],
        lopeAmp: [1.00, 0.93, 0.98, 0.92, 0.99, 0.93, 0.98, 0.92, 0.99, 0.93, 0.98, 0.92],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        pitchScale: 1.24, maxRpm: 6800, h2: 0.52, h3Base: 0.24, h3Gas: 0.58, turboWhistle: 0.0, roughnessFloor: 0.04
    ),
    "v12-60": EngineProfile(
        id: "v12-60",
        firingDeg: [0, 60, 120, 180, 240, 300, 360, 420, 480, 540, 600, 660],
        lopeAmp: [1.00, 0.97, 0.99, 0.96, 0.99, 0.97, 0.99, 0.96, 0.99, 0.97, 0.99, 0.97],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        pitchScale: 1.56, maxRpm: 8800, h2: 0.55, h3Base: 0.48, h3Gas: 0.92, turboWhistle: 0.0, roughnessFloor: 0.03
    ),
]

/// Engine-specific starter, inertia, and crank/stop physics tuning.
struct EngineDynamics {
    let flywheelInertia: Double   // 0.6 (light supercar) .. 1.4 (heavy muscle/V12)
    let crankRpm: Double          // starter motor cranking speed
    let catchFlareRpm: Double     // ignition catch flare RPM
    let starterHz: Double         // starter gear whine fundamental
}

let engineDynamics: [String: EngineDynamics] = [
    "muscle-v8":   EngineDynamics(flywheelInertia: 1.32, crankRpm: 185, catchFlareRpm: 1650, starterHz: 168),
    "bmw-b48":     EngineDynamics(flywheelInertia: 0.88, crankRpm: 255, catchFlareRpm: 1550, starterHz: 215),
    "v4-90":       EngineDynamics(flywheelInertia: 0.72, crankRpm: 270, catchFlareRpm: 1950, starterHz: 225),
    "boxer-h4":    EngineDynamics(flywheelInertia: 0.96, crankRpm: 225, catchFlareRpm: 1750, starterHz: 195),
    "audi-i5":     EngineDynamics(flywheelInertia: 0.86, crankRpm: 245, catchFlareRpm: 1850, starterHz: 210),
    "vw-vr5":      EngineDynamics(flywheelInertia: 1.02, crankRpm: 220, catchFlareRpm: 1600, starterHz: 192),
    "v6-60":       EngineDynamics(flywheelInertia: 0.85, crankRpm: 250, catchFlareRpm: 1850, starterHz: 212),
    "v6-90-odd":   EngineDynamics(flywheelInertia: 1.08, crankRpm: 205, catchFlareRpm: 1550, starterHz: 180),
    "bmw-i6":      EngineDynamics(flywheelInertia: 0.84, crankRpm: 260, catchFlareRpm: 1700, starterHz: 220),
    "rotary-13b":  EngineDynamics(flywheelInertia: 0.58, crankRpm: 335, catchFlareRpm: 2450, starterHz: 245),
    "flat-v8":     EngineDynamics(flywheelInertia: 0.64, crankRpm: 280, catchFlareRpm: 2350, starterHz: 235),
    "audi-a8-v8":  EngineDynamics(flywheelInertia: 1.15, crankRpm: 230, catchFlareRpm: 1500, starterHz: 198),
    "vw-w8":       EngineDynamics(flywheelInertia: 1.05, crankRpm: 235, catchFlareRpm: 1650, starterHz: 204),
    "gallardo-1":  EngineDynamics(flywheelInertia: 0.62, crankRpm: 290, catchFlareRpm: 2550, starterHz: 238),
    "gallardo-2":  EngineDynamics(flywheelInertia: 0.64, crankRpm: 285, catchFlareRpm: 2450, starterHz: 232),
    "audi-s8-v10": EngineDynamics(flywheelInertia: 0.94, crankRpm: 250, catchFlareRpm: 1950, starterHz: 210),
    "viper-v10":   EngineDynamics(flywheelInertia: 1.38, crankRpm: 190, catchFlareRpm: 1600, starterHz: 162),
    "audi-a8-w12": EngineDynamics(flywheelInertia: 1.18, crankRpm: 245, catchFlareRpm: 1550, starterHz: 205),
    "v12-60":      EngineDynamics(flywheelInertia: 0.60, crankRpm: 300, catchFlareRpm: 2650, starterHz: 242),
]

/// 7-band canonical haptic mixer obeying CANON-HD-01 §3 (muting reduces level, never boosts other bands).
struct EngineMixer {
    struct Band { var gain: Double = 1.0; var muted: Bool = false }
    var tick = Band()
    var fundamental = Band()
    var h2 = Band()
    var h3 = Band()
    var turbo = Band()
    var overrun = Band()
    var master = Band()

    mutating func setGain(_ key: String, _ value: Double) {
        let g = min(1.5, max(0.0, value))
        switch key.lowercased() {
        case "tick", "тік": tick.gain = g
        case "fundamental", "base", "база": fundamental.gain = g
        case "h2": h2.gain = g
        case "h3": h3.gain = g
        case "turbo", "турбо": turbo.gain = g
        case "overrun", "pops", "відстріли": overrun.gain = g
        case "master": master.gain = g
        default: break
        }
    }

    mutating func setMuted(_ key: String, _ muted: Bool) {
        switch key.lowercased() {
        case "tick", "тік": tick.muted = muted
        case "fundamental", "base", "база": fundamental.muted = muted
        case "h2": h2.muted = muted
        case "h3": h3.muted = muted
        case "turbo", "турбо": turbo.muted = muted
        case "overrun", "pops", "відстріли": overrun.muted = muted
        case "master": master.muted = muted
        default: break
        }
    }

    func activeWeight(_ band: Band, nominal: Double) -> Double {
        band.muted ? 0.0 : nominal * band.gain
    }
}

/// Nudges tones out of known Force Touch trackpad acoustic dead spots (1047–1109, 1661, 2093 Hz).
func avoidDeadSpot(_ hz: Double) -> Double {
    if hz >= 1047.0 && hz <= 1109.0 {
        return hz < 1078.0 ? 1044.0 : 1112.0
    }
    if hz >= 1638.0 && hz <= 1684.0 {
        return hz < 1661.0 ? 1635.0 : 1687.0
    }
    if hz >= 2070.0 && hz <= 2116.0 {
        return hz < 2093.0 ? 2067.0 : 2119.0
    }
    return hz
}

/// Multi-cylinder crank-angle engine synthesizer with dual-mode synthesis, 6-speed gearbox,
/// flywheel inertia, 7-band mixer, and realistic Start / Stop sequences.
func engineSynth(profileId: String, live: Bool, initialIdleHz: Double = 58.0) {
    var lock = os_unfair_lock()
    var activeProfile = engineProfiles[profileId] ?? engineProfiles["muscle-v8"]!
    var targetIdleHz = min(160.0, max(30.0, initialIdleHz))
    var targetGas = 0.0
    var targetBoost = 0.0
    var targetBankBias = 0.0
    var blipBoost = 0.0
    var gearMode = "auto"
    var manualGear = 1
    var mixer = EngineMixer()
    var wantStop = false
    var wantKill = false

    if live {
        DispatchQueue.global(qos: .utility).async {
            while let line = readLine(strippingNewline: true) {
                let parts = line.split(separator: " ")
                guard let cmdSub = parts.first else { continue }
                let cmd = String(cmdSub).lowercased()
                os_unfair_lock_lock(&lock)
                switch cmd {
                case "idle":
                    if parts.count > 1, let v = Double(parts[1]) {
                        targetIdleHz = min(160.0, max(30.0, v))
                    }
                case "gas":
                    if parts.count > 1, let v = Double(parts[1]) {
                        targetGas = min(1.0, max(0.0, v))
                    }
                case "boost":
                    if parts.count > 1, let v = Double(parts[1]) {
                        targetBoost = min(1.0, max(0.0, v))
                    }
                case "tilt":
                    if parts.count > 1, let v = Double(parts[1]) {
                        targetBankBias = min(1.0, max(-1.0, v))
                    }
                case "engine":
                    if parts.count > 1, let p = engineProfiles[String(parts[1])] {
                        activeProfile = p
                    }
                case "gear":
                    if parts.count > 1 {
                        let gArg = String(parts[1]).lowercased()
                        if gArg == "auto" {
                            gearMode = "auto"
                        } else if let gNum = Int(gArg), (1...6).contains(gNum) {
                            gearMode = "manual"
                            manualGear = gNum
                        }
                    }
                case "mixer":
                    if parts.count > 2, let g = Double(parts[2]) {
                        mixer.setGain(String(parts[1]), g)
                    }
                case "mute":
                    if parts.count > 2 {
                        let m = parts[2] == "1" || parts[2].lowercased() == "true"
                        mixer.setMuted(String(parts[1]), m)
                    }
                case "blip":
                    blipBoost = 0.96
                case "stop":
                    wantStop = true
                case "kill", "quit", "exit":
                    wantKill = true
                default:
                    break
                }
                os_unfair_lock_unlock(&lock)
                if cmd == "kill" || cmd == "quit" || cmd == "exit" { break }
            }
            os_unfair_lock_lock(&lock)
            if !wantStop { wantKill = true }
            os_unfair_lock_unlock(&lock)
        }
    }

    let gearRatios = [3.40, 2.25, 1.62, 1.24, 1.00, 0.82]
    let start = mach_absolute_time()
    var t = 0.0
    var lastEmit = -1.0
    var step = 0
    var smoothGas = 0.0
    var smoothBoost = 0.0
    var prevTargetGas = 0.0
    var popCooldown = 0.0
    var crankDeg = 0.0
    var rpm = 0.0
    var gear = 1
    var lastManualGear = 1
    var lastFiringIdx = 0
    var bankL = 0.0
    var bankR = 0.0

    // FSM & shift transient timers
    var fsmState = "CRANKING"
    var prevFsmState = ""
    var prevGear = 1
    var stateStart = 0.0
    var shiftCutTimer = 0.0
    var shiftFlashTimer = 0.0
    var shiftThumpTimer = 0.0
    var stopPhase = 0 // 0=coasting, 1=shudder, 2=cooling ticks, 3=done
    var coolingTicksRemaining = 4
    var nextCoolingTickAt = 0.0

    while !interrupted() {
        os_unfair_lock_lock(&lock)
        let prof = activeProfile
        let dyn = engineDynamics[prof.id] ?? EngineDynamics(flywheelInertia: 1.0, crankRpm: 230, catchFlareRpm: 1700, starterHz: 200)
        let idleHz = targetIdleHz
        let gasCmd = max(targetGas, blipBoost)
        let boostCmd = targetBoost
        let bankBias = targetBankBias
        blipBoost = max(0.0, blipBoost - 0.022)
        let curGearMode = gearMode
        let reqManualGear = manualGear
        let mx = mixer
        let doStop = wantStop
        let doKill = wantKill
        os_unfair_lock_unlock(&lock)

        if doKill { break }

        if doStop && fsmState != "STOPPING" {
            fsmState = "STOPPING"
            stateStart = t
            stopPhase = 0
            coolingTicksRemaining = 4
        }

        // Demo profile when running standalone `--v8`
        let effectiveGasCmd: Double
        if !live {
            if t > 10.5 && fsmState != "STOPPING" {
                fsmState = "STOPPING"
                stateStart = t
                stopPhase = 0
                coolingTicksRemaining = 4
            }
            if t < 1.8 { effectiveGasCmd = 0.0 }
            else if t < 3.4 { effectiveGasCmd = (t - 1.8) / 1.6 * 0.78 }
            else if t < 4.5 { effectiveGasCmd = 0.0 }
            else if t < 7.5 { effectiveGasCmd = min(1.0, (t - 4.5) / 1.4) }
            else { effectiveGasCmd = 0.0 }
        } else {
            effectiveGasCmd = gasCmd
        }

        let idleRpm = max(480.0, min(1450.0, idleHz * 11.8))

        // FSM Transitions (Start sequence -> Running -> Stop sequence)
        if fsmState != "STOPPING" {
            let stateAge = t - stateStart
            switch fsmState {
            case "CRANKING":
                if stateAge >= 0.62 {
                    fsmState = "IGNITION"
                    stateStart = t
                    shiftThumpTimer = 0.06
                }
            case "IGNITION":
                if stateAge >= 0.24 {
                    fsmState = "CATCH"
                    stateStart = t
                }
            case "CATCH":
                if stateAge >= 0.42 {
                    fsmState = "WARMUP"
                    stateStart = t
                }
            case "WARMUP":
                if effectiveGasCmd > 0.08 {
                    fsmState = effectiveGasCmd >= 0.60 ? "PULL" : "CRUISE"
                    stateStart = t
                } else if stateAge >= 0.70 {
                    fsmState = "IDLE"
                    stateStart = t
                }
            default:
                if effectiveGasCmd >= 0.60 { fsmState = "PULL" }
                else if effectiveGasCmd >= 0.06 { fsmState = "CRUISE" }
                else { fsmState = "IDLE" }
            }
        }

        // Manual gear selection
        if curGearMode == "manual" && reqManualGear != lastManualGear && fsmState != "STOPPING" {
            let oldRatio = gearRatios[gear - 1]
            let newRatio = gearRatios[reqManualGear - 1]
            gear = reqManualGear
            lastManualGear = reqManualGear
            rpm = max(idleRpm * 0.85, min(prof.maxRpm * 0.98, rpm * (newRatio / oldRatio)))
            shiftFlashTimer = 0.20
            shiftThumpTimer = 0.045
            shiftCutTimer = newRatio < oldRatio ? 0.075 : 0.03
        } else if curGearMode == "manual" {
            gear = reqManualGear
            lastManualGear = reqManualGear
        }

        // Smooth gas & boost
        let gasRate = effectiveGasCmd > smoothGas ? 0.16 : 0.055
        smoothGas += (effectiveGasCmd - smoothGas) * gasRate
        smoothBoost += (boostCmd - smoothBoost) * 0.15

        if prevTargetGas > 0.35 && effectiveGasCmd < 0.15 && fsmState != "STOPPING" {
            popCooldown = 0.48 + 0.30 * smoothBoost
        }
        prevTargetGas = effectiveGasCmd

        // Determine target RPM & inertia response
        let targetRpm: Double
        let inertiaRate: Double
        switch fsmState {
        case "CRANKING":
            targetRpm = dyn.crankRpm * (0.90 + 0.16 * sin(t * 24.0))
            inertiaRate = 0.28
        case "IGNITION":
            targetRpm = max(idleRpm * 1.15, dyn.catchFlareRpm * 0.65)
            inertiaRate = 0.35
        case "CATCH":
            targetRpm = dyn.catchFlareRpm
            inertiaRate = 0.28 / dyn.flywheelInertia
        case "WARMUP":
            targetRpm = idleRpm * 1.24
            inertiaRate = 0.10 / dyn.flywheelInertia
        case "STOPPING":
            targetRpm = 0.0
            inertiaRate = rpm > 420.0 ? (0.048 / dyn.flywheelInertia) : (0.085 / dyn.flywheelInertia)
        default:
            let gearLoadFactor = 1.0 - Double(gear - 1) * 0.035
            let boostPull = 1.0 + 0.06 * smoothBoost
            targetRpm = min(prof.maxRpm, (idleRpm + (prof.maxRpm - idleRpm) * pow(smoothGas, 0.90) * boostPull) * (0.94 + 0.06 * gearLoadFactor))
            inertiaRate = (effectiveGasCmd > smoothGas ? 0.14 : 0.065) / dyn.flywheelInertia
        }

        if rpm <= 1.0 && fsmState == "CRANKING" {
            rpm = dyn.crankRpm * 0.75
        } else {
            rpm += (targetRpm - rpm) * min(0.65, max(0.015, inertiaRate))
        }

        // Auto 6-speed gearbox shifts during cruise/pull
        if curGearMode == "auto" && (fsmState == "CRUISE" || fsmState == "PULL" || fsmState == "IDLE") {
            if rpm >= prof.maxRpm * 0.87 && gear < 6 && smoothGas > 0.25 {
                let oldRatio = gearRatios[gear - 1]
                gear += 1
                let newRatio = gearRatios[gear - 1]
                rpm = max(idleRpm * 1.25, rpm * (newRatio / oldRatio))
                shiftCutTimer = 0.085
                shiftFlashTimer = 0.22
                shiftThumpTimer = 0.048
            } else if (rpm <= max(idleRpm * 1.45, prof.maxRpm * 0.31) || (smoothGas < 0.05 && rpm <= idleRpm * 1.15)) && gear > 1 {
                let oldRatio = gearRatios[gear - 1]
                gear -= 1
                let newRatio = gearRatios[gear - 1]
                rpm = min(prof.maxRpm * 0.86, rpm * (newRatio / oldRatio))
                shiftFlashTimer = 0.18
                shiftThumpTimer = 0.036
            }
        }

        // Handle STOPPING phases (coast-down -> compression shudder -> cooling ticks -> exit)
        if fsmState == "STOPPING" {
            if stopPhase == 0 && rpm <= 440.0 {
                stopPhase = 1
            }
            if stopPhase == 1 && rpm <= 115.0 {
                stopPhase = 2
                rpm = 0.0
                nextCoolingTickAt = t + 0.14
            }
            if stopPhase == 2 {
                if t >= nextCoolingTickAt {
                    if coolingTicksRemaining > 0 {
                        let tickFreqs = [2680.0, 2940.0, 2510.0, 3120.0]
                        let tf = tickFreqs[4 - coolingTicksRemaining]
                        let tLevel = Float(0.36 * (Double(coolingTicksRemaining) / 4.0) * (mx.master.muted ? 0.0 : mx.master.gain))
                        if !mx.tick.muted {
                            play([(tf, 1.0)], ms: 10.0, level: tLevel)
                        }
                        coolingTicksRemaining -= 1
                        nextCoolingTickAt = t + Double.random(in: 0.14...0.24)
                    } else {
                        stopPhase = 3
                    }
                }
                if live {
                    let msg = String(
                        format: "{\"engine\":\"%@\",\"rpm\":0,\"hz\":0.0,\"crankDeg\":%.1f,\"firingIdx\":%d,\"gas\":0.000,\"boost\":0.000,\"gear\":%d,\"gearMode\":\"%@\",\"fsmState\":\"STOPPING\",\"bankL\":%.3f,\"bankR\":%.3f,\"shiftFlash\":false}\n",
                        prof.id, crankDeg, lastFiringIdx, gear, curGearMode, bankL, bankR
                    )
                    FileHandle.standardOutput.write(msg.data(using: .utf8)!)
                }
                if stopPhase == 3 { break }
                t += 0.035
                bankL = max(0, bankL - 0.12)
                bankR = max(0, bankR - 0.12)
                waitUntil(start + UInt64(t * ticksPerSecond))
                continue
            }
        }

        let n = prof.firingDeg.count
        let camRoughness = max(prof.roughnessFloor, 1.0 - smoothGas * 0.85)

        // Sweet-spot pitch mapping across gears (keeps primary energy inside 660-1050 Hz at load, avoiding dead spots)
        let rpmNorm = max(0.0, min(1.0, (rpm - idleRpm) / max(500.0, prof.maxRpm - idleRpm)))
        let baseIdleFreq = idleHz * prof.pitchScale
        let gearPitchTrim = 0.88 + 0.05 * Double(gear)
        let sweetCeiling = min(1038.0, max(665.0, baseIdleFreq * 4.4 + 340.0))
        let rawToneHz: Double
        if fsmState == "CRANKING" {
            rawToneHz = dyn.starterHz * (0.94 + 0.08 * sin(t * 22.0))
        } else if fsmState == "STOPPING" {
            rawToneHz = max(42.0, baseIdleFreq * max(0.45, rpm / max(480.0, idleRpm)))
        } else {
            rawToneHz = baseIdleFreq + (sweetCeiling * gearPitchTrim - baseIdleFreq) * pow(rpmNorm, 0.78)
        }
        let f = avoidDeadSpot(min(3400.0, max(36.0, rawToneHz * Double.random(in: 0.985...1.015))))

        // Dual-mode synthesis:
        //  - Low RPM (< ~1500 RPM): pulse-per-firing stroke
        //  - High RPM (>= ~1500 RPM): 10-25 ms integer-period harmonic windows aggregating crank firings
        let dtStep: Double
        var windowFirings = 0
        var avgAmpScale = 1.0
        var activeIdx = lastFiringIdx

        if rpm < 1500.0 || fsmState == "CRANKING" || fsmState == "STOPPING" {
            let idx = step % n
            let nextIdx = (step + 1) % n
            let curDeg = prof.firingDeg[idx]
            let nextDeg = nextIdx == 0 ? prof.firingDeg[0] + 720.0 : prof.firingDeg[nextIdx]
            let deltaDeg = max(12.0, nextDeg - curDeg)
            avgAmpScale = 1.0 - (1.0 - prof.lopeAmp[idx]) * camRoughness
            let timingScale = 1.0 + (prof.lopeTiming[idx] - 1.0) * camRoughness
            let safeRpm = max(120.0, rpm)
            let rawPeriod = (deltaDeg / (6.0 * safeRpm)) * timingScale
            dtStep = max(0.012, min(0.115, rawPeriod))
            let crankStep = (dtStep / max(0.001, rawPeriod)) * deltaDeg
            crankDeg = (curDeg + crankStep).truncatingRemainder(dividingBy: 720.0)
            activeIdx = idx
            windowFirings = 1
            let leftShift = 1.0 + max(0.0, -bankBias) * 0.45 - max(0.0, bankBias) * 0.25
            let rightShift = 1.0 + max(0.0, bankBias) * 0.45 - max(0.0, -bankBias) * 0.25
            if idx % 2 == 0 { bankL = min(1.0, bankL + 0.55 * leftShift) } else { bankR = min(1.0, bankR + 0.55 * rightShift) }
            step += 1
        } else {
            let targetWin = 0.014 + 0.008 * (1.0 - rpmNorm) // 14-22 ms
            let seg = min(0.025, max(0.010, max(1.0, (targetWin * f).rounded()) / f))
            dtStep = seg
            let degAdv = rpm * 6.0 * seg
            let prevCrank = crankDeg
            let nextCrank = prevCrank + degAdv
            var sumAmp = 0.0
            for k in 0..<n {
                let fd = prof.firingDeg[k]
                if (fd >= prevCrank && fd < nextCrank) || (nextCrank >= 720.0 && fd + 720.0 < nextCrank) {
                    windowFirings += 1
                    sumAmp += 1.0 - (1.0 - prof.lopeAmp[k]) * camRoughness
                    activeIdx = k
                    let leftShift = 1.0 + max(0.0, -bankBias) * 0.45 - max(0.0, bankBias) * 0.25
                    let rightShift = 1.0 + max(0.0, bankBias) * 0.45 - max(0.0, -bankBias) * 0.25
                    if k % 2 == 0 { bankL = min(1.0, bankL + 0.45 * leftShift) } else { bankR = min(1.0, bankR + 0.45 * rightShift) }
                }
            }
            if windowFirings == 0 {
                windowFirings = 1
                sumAmp = 1.0
            }
            avgAmpScale = sumAmp / Double(windowFirings)
            crankDeg = nextCrank.truncatingRemainder(dividingBy: 720.0)
            step += max(1, windowFirings)
        }
        lastFiringIdx = activeIdx

        // Decay bank heat and timers
        bankL = max(0.0, bankL - dtStep * 4.5)
        bankR = max(0.0, bankR - dtStep * 4.5)
        shiftCutTimer = max(0.0, shiftCutTimer - dtStep)
        shiftFlashTimer = max(0.0, shiftFlashTimer - dtStep)
        shiftThumpTimer = max(0.0, shiftThumpTimer - dtStep)

        // Build 7-band weighted tones (CANON-HD-01 §3)
        let f2 = avoidDeadSpot(min(3600.0, f * 1.98))
        let f3 = avoidDeadSpot(min(3800.0, f * 3.03))
        let fTick = avoidDeadSpot(min(3400.0, 260.0 + Double(windowFirings) * 45.0 + smoothGas * 280.0))

        let nomBase = 1.0
        let nomH2 = prof.h2
        let nomH3 = prof.h3Base + (prof.h3Gas + 0.25 * smoothBoost) * smoothGas
        let nomTick = 0.22 + 0.14 * Double(min(3, windowFirings))
        let nomTurbo = (prof.turboWhistle > 0 || smoothBoost > 0.08) ? max(prof.turboWhistle, 0.35 * smoothBoost) * max(smoothGas, smoothBoost * 0.7) : 0.0

        var nominalSum = nomBase + nomH2 + nomH3 + nomTick + nomTurbo
        var activeSum = 0.0
        var weightedTones: [(hz: Double, amp: Double)] = []

        func addBand(_ hzVal: Double, _ weight: Double, _ band: EngineMixer.Band) {
            guard weight > 0.001 else { return }
            let eff = mx.activeWeight(band, nominal: weight)
            if eff > 0.001 {
                weightedTones.append((hzVal, eff))
                activeSum += eff
            }
        }

        if fsmState == "CRANKING" {
            addBand(f, 0.75, mx.fundamental)
            addBand(avoidDeadSpot(f * 2.15), 0.35, mx.h2)
            addBand(avoidDeadSpot(85.0), 0.45, mx.tick)
            nominalSum = 1.55
        } else {
            addBand(f, nomBase, mx.fundamental)
            addBand(f2, nomH2, mx.h2)
            addBand(f3, nomH3, mx.h3)
            addBand(fTick, nomTick, mx.tick)
            if nomTurbo > 0.001 {
                let turboHz = avoidDeadSpot(min(3900.0, 880.0 + 1650.0 * max(smoothGas, smoothBoost)))
                addBand(turboHz, nomTurbo, mx.turbo)
            }
        }

        // Shift thump impulse mixed cleanly into packet
        if shiftThumpTimer > 0 {
            let thumpHz = avoidDeadSpot(145.0 + 95.0 * (shiftThumpTimer / 0.048))
            addBand(thumpHz, 0.85, mx.tick)
            nominalSum += 0.85
        }

        // Overrun pops / crackles + shift torque-cut crackle
        var popFired = false
        if popCooldown > 0 && fsmState != "STOPPING" {
            popCooldown -= dtStep
            if Double.random(in: 0...1) < (0.28 + 0.20 * smoothBoost) {
                let popW = 0.65 + 0.35 * smoothBoost
                nominalSum += popW
                addBand(avoidDeadSpot(min(3600.0, f * 4.2)), popW, mx.overrun)
                popFired = true
            }
        }
        if shiftCutTimer > 0 && Double.random(in: 0...1) < 0.45 {
            let cutPopW = 0.55
            nominalSum += cutPopW
            addBand(avoidDeadSpot(min(3500.0, f * 3.8)), cutPopW, mx.overrun)
            popFired = true
        }

        // Envelope & level attenuation obeying CANON-HD-01 §3
        var envelope = (0.68 + 0.32 * max(smoothGas, smoothBoost * 0.45)) * avgAmpScale
        if fsmState == "CRANKING" {
            envelope = 0.52 + 0.30 * max(0.0, sin(crankDeg * .pi / 90.0))
        } else if fsmState == "IGNITION" || fsmState == "CATCH" {
            envelope = min(1.0, 0.88 + 0.12 * avgAmpScale)
        } else if fsmState == "STOPPING" {
            let coastRatio = min(1.0, rpm / max(450.0, idleRpm))
            envelope = stopPhase == 1 ? (0.38 + 0.32 * max(0.0, sin(crankDeg * .pi / 90.0))) : (0.55 * coastRatio)
        }
        if shiftCutTimer > 0 && !popFired {
            envelope *= 0.24
        }
        if popFired {
            envelope = max(envelope, 0.96)
        }

        let masterFactor = mx.master.muted ? 0.0 : mx.master.gain
        let activeRatio = min(1.0, activeSum / max(nominalSum, 0.001))
        let level = Float(min(1.0, max(0.0, masterFactor * envelope * activeRatio)))

        if !weightedTones.isEmpty && level > 0.005 {
            let durFactor = rpm >= 1500.0 ? 0.95 : 0.84
            play(weightedTones, ms: dtStep * 1000.0 * durFactor, level: level)
        }

        let stateChanged = fsmState != prevFsmState || gear != prevGear
        if live && (stateChanged || t - lastEmit >= 0.036 || lastEmit < 0) {
            lastEmit = t
            prevFsmState = fsmState
            prevGear = gear
            let msg = String(
                format: "{\"engine\":\"%@\",\"rpm\":%.0f,\"hz\":%.1f,\"crankDeg\":%.1f,\"firingIdx\":%d,\"gas\":%.3f,\"boost\":%.3f,\"gear\":%d,\"gearMode\":\"%@\",\"fsmState\":\"%@\",\"bankL\":%.3f,\"bankR\":%.3f,\"shiftFlash\":%@}\n",
                prof.id, rpm, f, crankDeg, activeIdx, smoothGas, smoothBoost, gear, curGearMode, fsmState, bankL, bankR,
                shiftFlashTimer > 0 ? "true" : "false"
            )
            FileHandle.standardOutput.write(msg.data(using: .utf8)!)
        }

        t += dtStep
        waitUntil(start + UInt64(t * ticksPerSecond))
    }
}

// MARK: - Sensors, Calibration, IMU Bridge, Companion & Everyday Signals

/// Reads MacBook Lid Angle Sensor (`05AC:8104` UsagePage `0x20` Usage `0x8A`) via IOKit HID if available.
func readLidAngleDegrees() -> (connected: Bool, angleDeg: Double?, status: String) {
    let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    let match: [String: Any] = [
        kIOHIDVendorIDKey as String: 0x05AC,
        kIOHIDProductIDKey as String: 0x8104,
        kIOHIDPrimaryUsagePageKey as String: 0x20,
        kIOHIDPrimaryUsageKey as String: 0x8A,
    ]
    IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)
    IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    let openStatus = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
    defer {
        IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
    }
    guard let devSet = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>, let dev = devSet.first else {
        return (false, nil, "Lid sensor (05AC:8104 UP 0x20 U 0x8A) not present")
    }
    if openStatus != kIOReturnSuccess {
        return (true, nil, "Lid sensor detected (HID open status=\(openStatus))")
    }
    var latestAngle: Double? = nil
    if let elems = IOHIDDeviceCopyMatchingElements(dev, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] {
        let slot = UnsafeMutablePointer<Unmanaged<IOHIDValue>?>.allocate(capacity: 1)
        slot.initialize(to: nil)
        defer { slot.deinitialize(count: 1); slot.deallocate() }
        for el in elems {
            slot.pointee = nil
            let kr = slot.withMemoryRebound(to: Unmanaged<IOHIDValue>.self, capacity: 1) { ptr in
                IOHIDDeviceGetValue(dev, el, ptr)
            }
            if kr == kIOReturnSuccess, let v = slot.pointee?.takeUnretainedValue() {
                let iv = IOHIDValueGetIntegerValue(v)
                if iv >= 0 && iv <= 360 {
                    latestAngle = Double(iv)
                    break
                }
            }
        }
    }
    if latestAngle == nil {
        var reportBuf = [UInt8](repeating: 0, count: 16)
        var reportLen = CFIndex(reportBuf.count)
        if IOHIDDeviceGetReport(dev, kIOHIDReportTypeFeature, 1, &reportBuf, &reportLen) == kIOReturnSuccess, reportLen >= 3 {
            let raw = UInt16(reportBuf[1]) | (UInt16(reportBuf[2]) << 8)
            if raw <= 360 { latestAngle = Double(raw) }
        }
    }
    return (true, latestAngle, latestAngle != nil ? "ok" : "detected (awaiting lid movement)")
}

/// Probes Lid Angle, Multitouch contacts, and SPU IMU availability.
func probeSensors(json: Bool) {
    let lid = readLidAngleDegrees()

    // Probe MultitouchSupport without failing if absent
    var touchDevicesCount = 0
    var touchSample = Contact()
    if let createList, let list = createList()?.takeRetainedValue() {
        touchDevicesCount = CFArrayGetCount(list)
        deviceList = list
        if let getID, touchDevicesCount > 0, let raw = CFArrayGetValueAtIndex(list, 0) {
            var id: UInt64 = 0
            if getID(UnsafeMutableRawPointer(mutating: raw), &id) == 0 {
                motorDeviceID = id
            }
        }
        if startTouch() {
            usleep(120_000)
            touchSample = contact
            stopTouch()
        }
    }

    // Probe SPU IMU socket (~/.v8deck/imu.sock) and HID privilege status
    let sockPath = NSHomeDirectory() + "/.v8deck/imu.sock"
    var imuSocketActive = false
    var imuSample: String? = nil
    if FileManager.default.fileExists(atPath: sockPath) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd >= 0 {
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let bytes = sockPath.utf8CString
            if bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) {
                withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                    _ = bytes.withUnsafeBytes { memcpy(ptr, $0.baseAddress!, bytes.count) }
                }
                let ok = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
                if ok == 0 {
                    imuSocketActive = true
                    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    if poll(&pfd, 1, 120) > 0 {
                        var buf = [UInt8](repeating: 0, count: 256)
                        let n = read(fd, &buf, buf.count - 1)
                        if n > 0 {
                            imuSample = String(bytes: buf.prefix(n), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                }
            }
            close(fd)
        }
    }

    let imuMgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    let imuMatch: [String: Any] = [
        kIOHIDVendorIDKey as String: 0x05AC,
        kIOHIDProductIDKey as String: 0x8104,
        kIOHIDPrimaryUsagePageKey as String: 0xFF00,
    ]
    IOHIDManagerSetDeviceMatching(imuMgr, imuMatch as CFDictionary)
    let imuOpen = IOHIDManagerOpen(imuMgr, IOOptionBits(kIOHIDOptionsTypeNone))
    let imuCount = (IOHIDManagerCopyDevices(imuMgr) as? Set<IOHIDDevice>)?.count ?? 0
    IOHIDManagerClose(imuMgr, IOOptionBits(kIOHIDOptionsTypeNone))

    if json {
        let lidDegStr = lid.angleDeg.map { String(format: "%.1f", $0) } ?? "null"
        let imuStatus = imuSocketActive ? "bridge-connected" : (imuOpen == kIOReturnSuccess ? "direct-ready" : "requires-sudo")
        let outJson = """
        {"lid":{"connected":\(lid.connected),"angleDeg":\(lidDegStr),"status":"\(lid.status)"},"touch":{"devices":\(touchDevicesCount),"down":\(touchSample.down),"x":\(String(format: "%.3f", touchSample.x)),"y":\(String(format: "%.3f", touchSample.y)),"size":\(String(format: "%.3f", touchSample.size))},"imu":{"devices":\(imuCount),"socketActive":\(imuSocketActive),"status":"\(imuStatus)"}}
        """
        print(outJson)
    } else {
        print("V8Deck Sensor Probe:")
        print("  Lid Angle (05AC:8104 UP 0x20 U 0x8A): connected=\(lid.connected) angle=\(lid.angleDeg.map { String(format: "%.1f°", $0) } ?? "n/a") (\(lid.status))")
        print("  Touch (MultitouchSupport): devices=\(touchDevicesCount) down=\(touchSample.down) x=\(String(format: "%.2f", touchSample.x)) y=\(String(format: "%.2f", touchSample.y)) size=\(String(format: "%.2f", touchSample.size))")
        print("  SPU IMU (05AC:8104 UP 0xFF00 U 3/9): devices=\(imuCount) socket=\(imuSocketActive ? "connected" : "inactive") openStatus=\(imuOpen == kIOReturnSuccess ? "ok" : "needs sudo --imu-bridge")")
        if let imuSample { print("  IMU Sample: \(imuSample)") }
    }
}

/// Runs a 98-3951 Hz sweep while recording microphone peaks to ~/Library/Application Support/V8Deck/resonance.json.
func calibrateResonance() {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        .appendingPathComponent("V8Deck", isDirectory: true)
    try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
    let outUrl = appSupport.appendingPathComponent("resonance.json")

    let audioEngine = AVAudioEngine()
    let input = audioEngine.inputNode
    let fmt = input.outputFormat(forBus: 0)
    var peakLock = os_unfair_lock()
    var currentPeak: Float = 0.0
    var currentRms: Float = 0.0
    var micActive = false

    if fmt.channelCount > 0 && fmt.sampleRate > 0 {
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { buffer, _ in
            guard let ch = buffer.floatChannelData?[0] else { return }
            let n = Int(buffer.frameLength)
            guard n > 0 else { return }
            var mx: Float = 0.0
            var sq: Double = 0.0
            for i in 0..<n {
                let s = abs(ch[i])
                if s > mx { mx = s }
                sq += Double(ch[i] * ch[i])
            }
            let rms = Float(sqrt(sq / Double(n)))
            os_unfair_lock_lock(&peakLock)
            if mx > currentPeak { currentPeak = mx }
            if rms > currentRms { currentRms = rms }
            os_unfair_lock_unlock(&peakLock)
        }
        do {
            try audioEngine.start()
            micActive = true
        } catch {
            micActive = false
        }
    }

    let steps = 56
    var results: [[String: Any]] = []
    print("Calibrating trackpad resonance 98 Hz -> 3951 Hz (\(steps) steps, mic=\(micActive ? "active" : "fallback"))…")

    for i in 0..<steps where !interrupted() {
        let u = Double(i) / Double(steps - 1)
        let f = 98.0 * pow(3951.0 / 98.0, u)
        os_unfair_lock_lock(&peakLock)
        currentPeak = 0.0
        currentRms = 0.0
        os_unfair_lock_unlock(&peakLock)

        let seg = max(1, (0.045 * f).rounded()) / f
        let tStart = mach_absolute_time()
        var elapsed = 0.0
        while elapsed < 0.085 && !interrupted() {
            play([(f, 1.0)], ms: seg * 1000.0, level: 0.92)
            elapsed += seg
            waitUntil(tStart + UInt64(elapsed * ticksPerSecond))
        }
        usleep(12_000)

        os_unfair_lock_lock(&peakLock)
        let pk = currentPeak
        let rm = currentRms
        os_unfair_lock_unlock(&peakLock)

        let db = rm > 1e-6 ? 20.0 * log10(Double(rm)) : -120.0
        results.append([
            "hz": (f * 10.0).rounded() / 10.0,
            "peak": (Double(pk) * 10000.0).rounded() / 10000.0,
            "rms": (Double(rm) * 10000.0).rounded() / 10000.0,
            "dbfs": (db * 10.0).rounded() / 10.0,
        ])
    }

    if micActive {
        input.removeTap(onBus: 0)
        audioEngine.stop()
    }

    let sortedByRms = results.sorted { ($0["rms"] as? Double ?? 0) > ($1["rms"] as? Double ?? 0) }
    let topPeaks = Array(sortedByRms.prefix(5)).compactMap { $0["hz"] as? Double }
    let payload: [String: Any] = [
        "timestamp": ISO8601DateFormatter().string(from: Date()),
        "model": macModel(),
        "micActive": micActive,
        "rangeHz": [98, 3951],
        "topPeaksHz": topPeaks,
        "knownDeadSpotsHz": [1047, 1109, 1661, 2093],
        "samples": results,
    ]
    if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
        try? data.write(to: outUrl)
    }
    print("Saved resonance profile -> \(outUrl.path)")
    print("Top peaks (Hz): \(topPeaks.map { String(format: "%.1f", $0) }.joined(separator: ", "))")
}

/// Streams AppleSPUHIDDevice (UP 0xFF00 U 3/9) accel/gyro reports as JSON lines to ~/.v8deck/imu.sock.
func runImuBridge() {
    signal(SIGPIPE, SIG_IGN)
    let dirPath = NSHomeDirectory() + "/.v8deck"
    try? FileManager.default.createDirectory(atPath: dirPath, withIntermediateDirectories: true)
    let sockPath = dirPath + "/imu.sock"
    unlink(sockPath)

    let serverFd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard serverFd >= 0 else { fail("Unable to create UNIX socket at \(sockPath)") }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = sockPath.utf8CString
    let sunPathCap = MemoryLayout.size(ofValue: addr.sun_path)
    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
        _ = pathBytes.withUnsafeBytes { memcpy(ptr, $0.baseAddress!, min(pathBytes.count, sunPathCap)) }
    }
    let bindOk = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.bind(serverFd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard bindOk == 0, listen(serverFd, 8) == 0 else {
        close(serverFd)
        fail("Failed to bind/listen on \(sockPath)")
    }
    chmod(sockPath, 0o666)
    _ = fcntl(serverFd, F_SETFL, O_NONBLOCK)

    var clientsLock = os_unfair_lock()
    var clients: [Int32] = []

    func broadcast(_ line: String) {
        guard let data = line.data(using: .utf8) else { return }
        os_unfair_lock_lock(&clientsLock)
        var alive: [Int32] = []
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for fd in clients {
                let sent = Darwin.send(fd, base, data.count, 0)
                if sent >= 0 || errno == EAGAIN || errno == EWOULDBLOCK {
                    alive.append(fd)
                } else {
                    close(fd)
                }
            }
        }
        clients = alive
        os_unfair_lock_unlock(&clientsLock)
    }

    func tryWakeSPU() -> Bool {
        var iter: io_iterator_t = 0
        guard let matching = IOServiceMatching("AppleSPUHIDDriver") else { return false }
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iter) }
        var anyOk = false
        let props: [String: Any] = [
            "SensorPropertyReportingState": 1,
            "SensorPropertyPowerState": 1,
            "ReportInterval": 20_000,
        ]
        while case let svc = IOIteratorNext(iter), svc != 0 {
            if IORegistryEntrySetCFProperties(svc, props as CFDictionary) == KERN_SUCCESS {
                anyOk = true
            }
            IOObjectRelease(svc)
        }
        return anyOk
    }
    _ = tryWakeSPU()

    let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    let match: [String: Any] = [
        kIOHIDVendorIDKey as String: 0x05AC,
        kIOHIDProductIDKey as String: 0x8104,
        kIOHIDPrimaryUsagePageKey as String: 0xFF00,
    ]
    IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)
    let openStatus = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
    if openStatus != kIOReturnSuccess {
        close(serverFd)
        unlink(sockPath)
        fail("SPU IMU HID open failed (code \(openStatus)). Run with sudo:\n  sudo nospeaker --imu-bridge")
    }

    let devices = (IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>) ?? []
    var reportPtrs: [UnsafeMutablePointer<UInt8>] = []
    final class BridgeBox {
        let usage: Int
        let emit: (String) -> Void
        init(usage: Int, emit: @escaping (String) -> Void) { self.usage = usage; self.emit = emit }
    }
    var boxes: [BridgeBox] = []
    for dev in devices {
        let usage = (IOHIDDeviceGetProperty(dev, kIOHIDPrimaryUsageKey as CFString) as? Int) ?? 0
        guard usage == 3 || usage == 9 else { continue }
        let ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
        ptr.initialize(repeating: 0, count: 64)
        reportPtrs.append(ptr)
        let box = BridgeBox(usage: usage) { line in broadcast(line) }
        boxes.append(box)
        let ctx = Unmanaged.passUnretained(box).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(dev, ptr, 64, { context, _, _, _, _, report, reportLength in
            guard let context, reportLength >= 16 else { return }
            let b = Unmanaged<BridgeBox>.fromOpaque(context).takeUnretainedValue()
            let off = reportLength >= 22 ? 6 : 4
            let x = Double(report.advanced(by: off).withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee }) / 65536.0
            let y = Double(report.advanced(by: off + 4).withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee }) / 65536.0
            let z = Double(report.advanced(by: off + 8).withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee }) / 65536.0
            let kind = b.usage == 3 ? "accel" : "gyro"
            let jsonLine = String(format: "{\"ts\":%.4f,\"usage\":%d,\"type\":\"%@\",\"x\":%.5f,\"y\":%.5f,\"z\":%.5f}\n", now(), b.usage, kind, x, y, z)
            b.emit(jsonLine)
        }, ctx)
    }
    defer {
        for p in reportPtrs { p.deinitialize(count: 64); p.deallocate() }
    }

    IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    print("IMU bridge streaming \(boxes.count) SPU sensors -> \(sockPath) (Ctrl-C to stop)")

    while !stopRequested && !jumpToCredits {
        let client = accept(serverFd, nil, nil)
        if client >= 0 {
            _ = fcntl(client, F_SETFL, O_NONBLOCK)
            os_unfair_lock_lock(&clientsLock)
            clients.append(client)
            os_unfair_lock_unlock(&clientsLock)
        }
        CFRunLoopRunInMode(.defaultMode, 0.02, false)
    }

    IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
    os_unfair_lock_lock(&clientsLock)
    for fd in clients { close(fd) }
    clients.removeAll()
    os_unfair_lock_unlock(&clientsLock)
    close(serverFd)
    unlink(sockPath)
}

/// Streams live Lid Angle, Multitouch contacts, and SPU IMU (direct or socket) as NDJSON lines (~25 Hz).
func streamSensorsLive() {
    setbuf(stdout, nil)
    // Open Lid Angle HID once
    let lidMgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    let lidMatch: [String: Any] = [
        kIOHIDVendorIDKey as String: 0x05AC,
        kIOHIDProductIDKey as String: 0x8104,
        kIOHIDPrimaryUsagePageKey as String: 0x20,
        kIOHIDPrimaryUsageKey as String: 0x8A,
    ]
    IOHIDManagerSetDeviceMatching(lidMgr, lidMatch as CFDictionary)
    IOHIDManagerScheduleWithRunLoop(lidMgr, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    let lidOpen = IOHIDManagerOpen(lidMgr, IOOptionBits(kIOHIDOptionsTypeNone))
    let lidDev = (IOHIDManagerCopyDevices(lidMgr) as? Set<IOHIDDevice>)?.first
    defer {
        IOHIDManagerUnscheduleFromRunLoop(lidMgr, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(lidMgr, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    // Wake & attach Multitouch if available
    var touchDevicesCount = 0
    if let createList, let list = createList()?.takeRetainedValue() {
        touchDevicesCount = CFArrayGetCount(list)
        deviceList = list
        if let getID, touchDevicesCount > 0, let raw = CFArrayGetValueAtIndex(list, 0) {
            var id: UInt64 = 0
            if getID(UnsafeMutableRawPointer(mutating: raw), &id) == 0 {
                motorDeviceID = id
            }
        }
    }
    let touchReady = startTouch()
    defer { if touchReady { stopTouch() } }

    // Try waking AppleSPUHIDDriver directly (or read ~/.v8deck/imu.sock)
    var iter: io_iterator_t = 0
    if let matching = IOServiceMatching("AppleSPUHIDDriver"),
       IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS {
        let props: [String: Any] = ["SensorPropertyReportingState": 1, "SensorPropertyPowerState": 1, "ReportInterval": 20_000]
        while case let svc = IOIteratorNext(iter), svc != 0 {
            _ = IORegistryEntrySetCFProperties(svc, props as CFDictionary)
            IOObjectRelease(svc)
        }
        IOObjectRelease(iter)
    }

    var imuLock = os_unfair_lock()
    var imuActive = false
    var ax = 0.0, ay = 0.0, az = 1.0
    var gx = 0.0, gy = 0.0, gz = 0.0
    var imuReportPtrs: [UnsafeMutablePointer<UInt8>] = []

    final class StreamImuBox {
        let isAccel: Bool
        let onSample: (Bool, Double, Double, Double) -> Void
        init(isAccel: Bool, onSample: @escaping (Bool, Double, Double, Double) -> Void) {
            self.isAccel = isAccel; self.onSample = onSample
        }
    }
    var imuBoxes: [StreamImuBox] = []
    let imuMgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    let imuMatch: [String: Any] = [kIOHIDVendorIDKey as String: 0x05AC, kIOHIDProductIDKey as String: 0x8104, kIOHIDPrimaryUsagePageKey as String: 0xFF00]
    IOHIDManagerSetDeviceMatching(imuMgr, imuMatch as CFDictionary)
    IOHIDManagerScheduleWithRunLoop(imuMgr, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    if IOHIDManagerOpen(imuMgr, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess,
       let imuDevs = IOHIDManagerCopyDevices(imuMgr) as? Set<IOHIDDevice> {
        for dev in imuDevs {
            let usage = (IOHIDDeviceGetProperty(dev, kIOHIDPrimaryUsageKey as CFString) as? Int) ?? 0
            guard usage == 3 || usage == 9 else { continue }
            let ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
            ptr.initialize(repeating: 0, count: 64)
            imuReportPtrs.append(ptr)
            let box = StreamImuBox(isAccel: usage == 3) { isAccel, x, y, z in
                os_unfair_lock_lock(&imuLock)
                imuActive = true
                if isAccel { ax = x; ay = y; az = z } else { gx = x; gy = y; gz = z }
                os_unfair_lock_unlock(&imuLock)
            }
            imuBoxes.append(box)
            IOHIDDeviceRegisterInputReportCallback(dev, ptr, 64, { ctx, _, _, _, _, report, len in
                guard let ctx, len >= 16 else { return }
                let b = Unmanaged<StreamImuBox>.fromOpaque(ctx).takeUnretainedValue()
                let off = len >= 22 ? 6 : 4
                let x = Double(report.advanced(by: off).withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee }) / 65536.0
                let y = Double(report.advanced(by: off + 4).withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee }) / 65536.0
                let z = Double(report.advanced(by: off + 8).withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee }) / 65536.0
                b.onSample(b.isAccel, x, y, z)
            }, Unmanaged.passUnretained(box).toOpaque())
        }
    }
    defer {
        IOHIDManagerUnscheduleFromRunLoop(imuMgr, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(imuMgr, IOOptionBits(kIOHIDOptionsTypeNone))
        for p in imuReportPtrs { p.deinitialize(count: 64); p.deallocate() }
    }

    // Also poll ~/.v8deck/imu.sock in background if user runs `sudo nospeaker --imu-bridge`
    DispatchQueue.global(qos: .utility).async {
        let sockPath = NSHomeDirectory() + "/.v8deck/imu.sock"
        while !stopRequested {
            if !FileManager.default.fileExists(atPath: sockPath) {
                usleep(400_000)
                continue
            }
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { usleep(400_000); continue }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let bytes = sockPath.utf8CString
            if bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) {
                withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                    _ = bytes.withUnsafeBytes { memcpy(ptr, $0.baseAddress!, bytes.count) }
                }
                let ok = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
                if ok == 0 {
                    var buf = [UInt8](repeating: 0, count: 1024)
                    var lineBuf = ""
                    while !stopRequested {
                        let n = read(fd, &buf, buf.count)
                        if n <= 0 { break }
                        lineBuf += String(bytes: buf.prefix(n), encoding: .utf8) ?? ""
                        while let nl = lineBuf.firstIndex(of: "\n") {
                            let line = String(lineBuf[..<nl])
                            lineBuf = String(lineBuf[lineBuf.index(after: nl)...])
                            if let d = line.data(using: .utf8),
                               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                               let typ = obj["type"] as? String,
                               let x = obj["x"] as? Double,
                               let y = obj["y"] as? Double,
                               let z = obj["z"] as? Double {
                                os_unfair_lock_lock(&imuLock)
                                imuActive = true
                                if typ == "accel" { ax = x; ay = y; az = z } else { gx = x; gy = y; gz = z }
                                os_unfair_lock_unlock(&imuLock)
                            }
                        }
                    }
                }
            }
            close(fd)
            usleep(400_000)
        }
    }

    var prevAngle: Double? = nil
    var prevT = now()
    var lidVel = 0.0
    while !stopRequested && !jumpToCredits {
        CFRunLoopRunInMode(.defaultMode, 0.04, false)
        let curT = now()
        let dt = max(0.01, curT - prevT)
        prevT = curT

        var curAngle: Double? = nil
        if lidOpen == kIOReturnSuccess, let dev = lidDev {
            var reportBuf = [UInt8](repeating: 0, count: 16)
            var reportLen = CFIndex(reportBuf.count)
            if IOHIDDeviceGetReport(dev, kIOHIDReportTypeFeature, 1, &reportBuf, &reportLen) == kIOReturnSuccess, reportLen >= 3 {
                let raw = UInt16(reportBuf[1]) | (UInt16(reportBuf[2]) << 8)
                if raw <= 360 { curAngle = Double(raw) }
            }
        }
        if let a = curAngle {
            if let pa = prevAngle {
                let inst = (a - pa) / dt
                lidVel = lidVel * 0.55 + inst * 0.45
            }
            prevAngle = a
        } else {
            lidVel *= 0.7
        }

        let tc = contact
        os_unfair_lock_lock(&imuLock)
        let iAct = imuActive
        let cax = ax, cay = ay, caz = az, cgx = gx, cgy = gy, cgz = gz
        os_unfair_lock_unlock(&imuLock)
        let roll = atan2(cax, max(0.05, hypot(cay, caz))) * 180.0 / .pi
        let pitch = atan2(cay, max(0.05, hypot(cax, caz))) * 180.0 / .pi

        let angleStr = curAngle.map { String(format: "%.1f", $0) } ?? "null"
        let line = String(
            format: "{\"lid\":{\"connected\":%@,\"angleDeg\":%@,\"vel\":%.1f},\"touch\":{\"devices\":%d,\"down\":%@,\"x\":%.3f,\"y\":%.3f,\"size\":%.3f},\"imu\":{\"active\":%@,\"roll\":%.1f,\"pitch\":%.1f,\"ax\":%.3f,\"ay\":%.3f,\"az\":%.3f,\"gx\":%.3f,\"gy\":%.3f,\"gz\":%.3f}}\n",
            lidDev != nil ? "true" : "false", angleStr, lidVel,
            touchDevicesCount, tc.down ? "true" : "false", tc.x, tc.y, tc.size,
            iAct ? "true" : "false", roll, pitch, cax, cay, caz, cgx, cgy, cgz
        )
        FileHandle.standardOutput.write(line.data(using: .utf8)!)
    }
}

/// Interactive BotLab haptic CLI (`airlock`, `safe`, `level`, `radar`, `accordion`, `typewriter`).
func runLabCli(mode initialMode: String) {
    setbuf(stdout, nil)
    var active = initialMode.lowercased()
    var lock = os_unfair_lock()
    var quit = false
    var lidDeg = 105.0
    var lidVel = 0.0
    var touchDown = false
    var touchX = 0.5
    var touchY = 0.5
    var pressure = 0.0
    var rollDeg = 0.0
    var pitchDeg = 0.0
    var safeDial = 0
    var safeStage = 0
    let combo = [18, 42, 7]
    var safeUnlocked = false
    var targetAngle = 215.0
    var lastDetentStep = Int(105.0 / 10.0)
    var strikeCount = 0

    DispatchQueue.global(qos: .utility).async {
        while let line = readLine(strippingNewline: true) {
            let parts = line.split(separator: " ")
            guard let cmd = parts.first else { continue }
            os_unfair_lock_lock(&lock)
            switch cmd {
            case "mode":
                if parts.count > 1 { active = String(parts[1]).lowercased(); safeStage = 0; safeUnlocked = false; strikeCount = 0 }
            case "lid":
                if parts.count > 2, let a = Double(parts[1]), let v = Double(parts[2]) { lidDeg = a; lidVel = v }
            case "touch":
                if parts.count > 4, let x = Double(parts[1]), let y = Double(parts[2]), let p = Double(parts[3]), let d = Int(parts[4]) {
                    touchX = x; touchY = y; pressure = p; touchDown = d != 0
                }
            case "tilt":
                if parts.count > 2, let r = Double(parts[1]), let pt = Double(parts[2]) { rollDeg = r; pitchDeg = pt }
            case "strike":
                strikeCount += 1
                let f = 900.0 + pressure * 250.0
                play([(f, 1.0), (150.0, 0.7)], ms: 12, level: Float(min(1.0, 0.45 + pressure * 0.5)))
                if strikeCount % 60 == 0 {
                    play([(1975.5, 1.0)], ms: 90, level: 0.9)
                }
            case "reset":
                safeStage = 0; safeUnlocked = false; strikeCount = 0; targetAngle = Double.random(in: 30...330)
            case "stop", "quit":
                quit = true
            default: break
            }
            os_unfair_lock_unlock(&lock)
            if cmd == "stop" || cmd == "quit" { break }
        }
        os_unfair_lock_lock(&lock)
        quit = true
        os_unfair_lock_unlock(&lock)
    }

    var lastReport = 0.0
    let start = mach_absolute_time()
    while !interrupted() {
        os_unfair_lock_lock(&lock)
        let m = active
        let q = quit
        let ld = lidDeg, lv = lidVel
        let tx = touchX, ty = touchY, pr = pressure, td = touchDown
        let rl = rollDeg, pt = pitchDeg
        os_unfair_lock_unlock(&lock)
        if q { break }

        let t = now()
        switch m {
        case "airlock":
            let step = Int((ld / 10.0).rounded())
            if step != lastDetentStep {
                lastDetentStep = step
                play([(900, 0.7), (150, 1.0)], ms: 14, level: Float(min(1.0, 0.7 + pr * 0.3)))
            } else if abs(lv) > 6.0 {
                let f1 = 466.0 + min(400.0, abs(lv) * 2.5)
                play([(f1, 1.0), (1319.0, 0.45)], ms: 16, level: Float(min(1.0, abs(lv) / 90.0 * (0.6 + pr * 0.4))))
            }
            usleep(22_000)
        case "safe":
            if td {
                let ang = atan2(ty - 0.5, tx - 0.5)
                let norm = (ang + .pi) / (2 * .pi)
                let pos = Int((norm * 60.0).rounded()) % 60
                if pos != safeDial {
                    safeDial = pos
                    let target = combo[min(safeStage, 2)]
                    if abs(pos - target) <= 1 {
                        play([(380, 1.0), (190, 0.6)], ms: 28, level: Float(min(1.0, 0.8 + pr * 0.2)))
                        if pos == target {
                            safeStage += 1
                            if safeStage >= 3 {
                                safeUnlocked = true
                                play([(784, 0.6), (988, 0.7), (1175, 0.8)], ms: 180, level: 0.95)
                            }
                        }
                    } else {
                        play([(1200, 1.0)], ms: 9, level: Float(0.35 + pr * 0.35))
                    }
                }
            }
            usleep(20_000)
        case "level":
            let err = sqrt(rl * rl + pt * pt)
            let sens = 1.0 + pr * 1.8
            let f2 = 880.0 * pow(2.0, min(6.0, err * 0.12 * sens) / 12.0)
            play([(880.0, 1.0), (f2, 0.85)], ms: 42, level: Float(0.45 + min(0.5, err / 25.0)))
            usleep(45_000)
        case "radar":
            let userDeg = ((atan2(ty - 0.5, tx - 0.5) * 180.0 / .pi) + 360.0).truncatingRemainder(dividingBy: 360.0)
            let diff = abs(((userDeg - targetAngle + 540.0).truncatingRemainder(dividingBy: 360.0)) - 180.0)
            let prox = max(0.0, 1.0 - diff / 180.0)
            let freq = 784.0 + prox * 1180.0
            let periodMs = Int(900 - prox * 740)
            play([(freq, 1.0)], ms: 28, level: Float(min(1.0, 0.4 + prox * 0.4 + pr * 0.25)))
            usleep(useconds_t(max(90_000, periodMs * 1000)))
        case "accordion":
            if td || abs(lv) > 5.0 {
                let scale = [784.0, 880.0, 988.0, 1175.0, 1319.0]
                let idx = min(4, max(0, Int(tx * 5.0)))
                let f = scale[idx] * (ty < 0.5 ? 1.0 : 0.5)
                let lvl = Float(min(1.0, max(0.25, abs(lv) / 70.0 + pr * 0.65)))
                play([(f, 1.0), (f * 1.5, 0.45)], ms: 34, level: lvl)
            }
            usleep(36_000)
        default:
            usleep(40_000)
        }

        if t - lastReport >= 0.08 {
            lastReport = t
            let curTarget = combo[min(safeStage, 2)]
            let out = "{\"lab\":\"\(m)\",\"dial\":\(safeDial),\"target\":\(curTarget),\"stage\":\(safeStage),\"unlocked\":\(safeUnlocked),\"strikes\":\(strikeCount),\"lid\":\(String(format: "%.1f", ld)),\"pressure\":\(String(format: "%.2f", pr))}\n"
            FileHandle.standardOutput.write(out.data(using: .utf8)!)
        }
        _ = start
    }
}

/// Interactive touch + lid companion mode (`eve`, `walle`, or `duo`).
func runCompanion(mode initialMode: String) {
    var activeChar = ["eve", "walle", "duo"].contains(initialMode.lowercased()) ? initialMode.lowercased() : "duo"
    let touchReady = startTouch()
    defer { if touchReady { stopTouch() } }

    func playChirp(_ f0: Double, _ f1: Double, dur: Double, harmonic: Double = 1.5, level: Float = 0.85) {
        let t0 = mach_absolute_time()
        var t = 0.0
        let step = 0.014
        while t < dur && !interrupted() {
            let u = t / dur
            let f = avoidDeadSpot(f0 * pow(f1 / f0, u))
            let env = Float(min(1.0, u * 6.0) * (1.0 - 0.3 * u))
            var tones: [(Double, Double)] = [(f, 1.0)]
            if harmonic > 0 { tones.append((avoidDeadSpot(min(3800.0, f * harmonic)), 0.45)) }
            play(tones, ms: step * 1000.0 * 1.1, level: level * env)
            t += step
            waitUntil(t0 + UInt64(t * ticksPerSecond))
        }
    }

    func playCue(_ cue: String, char: String) {
        let c = char == "duo" ? (["greet", "giggle", "scan"].contains(cue) ? "eve" : "walle") : char
        if c == "eve" {
            switch cue {
            case "greet":
                playChirp(880, 1760, dur: 0.14, harmonic: 1.5, level: 0.80)
                pause(0.03)
                playChirp(1320, 2240, dur: 0.16, harmonic: 1.4, level: 0.85)
            case "giggle":
                for f in [1180.0, 1480.0, 1320.0, 1860.0] where !interrupted() {
                    playChirp(f, f * 1.32, dur: 0.075, harmonic: 1.5, level: 0.88)
                    pause(0.015)
                }
            case "scan":
                playChirp(1480, 2400, dur: 0.24, harmonic: 1.25, level: 0.78)
            default:
                playChirp(780, 1320, dur: 0.11, harmonic: 1.5, level: 0.72)
            }
        } else {
            switch cue {
            case "greet":
                playChirp(210, 340, dur: 0.16, harmonic: 1.45, level: 0.85)
                pause(0.04)
                playChirp(320, 480, dur: 0.14, harmonic: 1.35, level: 0.88)
            case "crunch":
                for f in [82.0, 118.0, 74.0, 136.0] where !interrupted() {
                    play([(f, 1.0), (f * 1.38, 0.75)], ms: 34, level: 0.96)
                    pause(0.024)
                }
            case "scan":
                playChirp(145, 290, dur: 0.22, harmonic: 1.5, level: 0.80)
            default:
                playChirp(180, 260, dur: 0.12, harmonic: 1.4, level: 0.76)
            }
        }
    }

    var cmdLock = os_unfair_lock()
    var pendingCmds: [String] = ["greet"]
    var syntheticDown = false
    var syntheticX = 0.5
    var syntheticY = 0.5
    var syntheticPressure = 0.0

    DispatchQueue.global(qos: .utility).async {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(separator: " ")
            os_unfair_lock_lock(&cmdLock)
            if parts[0] == "touch" && parts.count >= 4 {
                syntheticDown = (Double(parts[3]) ?? 0) > 0.02
                syntheticX = Double(parts[1]) ?? 0.5
                syntheticY = Double(parts[2]) ?? 0.5
                syntheticPressure = Double(parts[3]) ?? 0.0
            } else if ["eve", "walle", "duo"].contains(String(parts[0])) {
                activeChar = String(parts[0])
                pendingCmds.append("greet")
            } else if parts[0] == "stop" || parts[0] == "quit" {
                stopRequested = true
            } else {
                pendingCmds.append(trimmed)
            }
            os_unfair_lock_unlock(&cmdLock)
            if parts[0] == "stop" || parts[0] == "quit" { break }
        }
    }

    print("Companion active [\(activeChar.uppercased())] · touch=\(touchReady ? "on" : "off") · commands: eve|walle|duo|greet|giggle|crunch|scan|stop")
    var lastLid = readLidAngleDegrees().angleDeg
    var lastLidPoll = 0.0
    var lastTouchAt = -1.0

    while !interrupted() {
        os_unfair_lock_lock(&cmdLock)
        let cmds = pendingCmds
        pendingCmds.removeAll()
        let ch = activeChar
        let sDown = syntheticDown
        let sX = syntheticX
        let sY = syntheticY
        let sP = syntheticPressure
        os_unfair_lock_unlock(&cmdLock)

        for cue in cmds where !interrupted() {
            playCue(cue, char: ch)
        }

        let t = now()
        if t - lastLidPoll > 0.20 {
            lastLidPoll = t
            if let curLid = readLidAngleDegrees().angleDeg {
                if let prev = lastLid, abs(curLid - prev) > 2.5 {
                    playCue("scan", char: ch)
                    print(String(format: "  lid -> %.1f°", curLid))
                }
                lastLid = curLid
            }
        }

        let hw = contact
        let isDown = hw.down || sDown
        let px = hw.down ? Double(hw.x) : sX
        let py = hw.down ? Double(hw.y) : sY
        let pressure = hw.down ? min(1.0, max(0.0, Double(hw.size) * 0.85)) : sP

        if isDown && (t - lastTouchAt > 0.045) {
            lastTouchAt = t
            let persona = ch == "duo" ? (px < 0.5 ? "walle" : "eve") : ch
            if persona == "eve" {
                if pressure > 0.58 {
                    playCue("giggle", char: "eve")
                } else {
                    let f = avoidDeadSpot(780.0 + 950.0 * px + 260.0 * py)
                    play([(f, 1.0), (avoidDeadSpot(f * 1.5), 0.45)], ms: 34.0, level: Float(0.35 + 0.55 * pressure))
                }
            } else {
                if pressure > 0.58 {
                    playCue("crunch", char: "walle")
                } else {
                    let f = avoidDeadSpot(145.0 + 185.0 * px + 65.0 * py)
                    play([(f, 1.0), (avoidDeadSpot(f * 1.42), 0.65)], ms: 38.0, level: Float(0.40 + 0.55 * pressure))
                }
            }
        }
        usleep(20_000)
    }
}

/// Ultra-low-latency Gyro Pad pulse player (Twitter pull-to-refresh tension ticks, peak double-snap, spring return & wall).
func runGyroPadCli() {
    setbuf(stdout, nil)
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
    while !interrupted(), let line = readLine(strippingNewline: true) {
        let parts = line.split(separator: " ")
        guard let cmd = parts.first?.lowercased() else { continue }
        let lvl = parts.count > 1 ? Float(min(1.0, max(0.05, Double(parts[1]) ?? 0.7))) : 0.7
        let hzArg = parts.count > 2 ? min(3200.0, max(90.0, Double(parts[2]) ?? 220.0)) : 220.0
        switch cmd {
        case "tick":
            let f1 = avoidDeadSpot(hzArg)
            let f2 = avoidDeadSpot(min(3200.0, f1 * 2.15))
            play([(f1, 1.0), (f2, 0.36)], ms: 8.0, level: lvl)
        case "peak":
            play([(avoidDeadSpot(215.0), 1.0), (avoidDeadSpot(670.0), 0.45)], ms: 7.5, level: min(1.0, lvl * 0.74))
            usleep(13_000)
            play([(avoidDeadSpot(340.0), 1.0), (avoidDeadSpot(890.0), 0.58)], ms: 16.0, level: lvl)
        case "return":
            play([(avoidDeadSpot(175.0), 1.0), (avoidDeadSpot(430.0), 0.32)], ms: 9.0, level: min(1.0, lvl * 0.62))
        case "wall":
            play([(avoidDeadSpot(115.0), 1.0), (avoidDeadSpot(260.0), 0.52)], ms: 20.0, level: lvl)
        case "stop", "kill", "quit", "exit":
            return
        default:
            break
        }
    }
}

/// Short non-intrusive everyday haptic notifications (`build-ok`, `build-fail`, `needs-input`, `tick`).
func playSignal(_ kind: String) {
    switch kind.lowercased() {
    case "build-ok", "ok":
        play([(659.25, 1.0), (987.77, 0.4)], ms: 46, level: 0.62)
        pause(0.055)
        play([(987.77, 1.0), (1318.5, 0.45)], ms: 72, level: 0.72)
    case "build-fail", "fail", "error":
        play([(185.0, 1.0), (260.0, 0.65)], ms: 75, level: 0.78)
        pause(0.065)
        play([(130.0, 1.0), (190.0, 0.7)], ms: 110, level: 0.84)
    case "needs-input", "input", "ask":
        play([(880.0, 1.0)], ms: 36, level: 0.58)
        pause(0.065)
        play([(1174.66, 1.0), (1760.0, 0.35)], ms: 58, level: 0.65)
    case "tick", "detent":
        play([(720.0, 1.0), (240.0, 0.6)], ms: 12, level: 0.55)
    default:
        usageError("Unknown signal \"\(kind)\". Use build-ok, build-fail, needs-input, or tick.")
    }
}

/// Drums, bass and (from `rapBar`) a rapped line, mixed into each actuation. Everything restarts on one
/// carrier period: the bass note, or the voice's own pitch while it raps, so the ear hears that as the low
/// note. While the voice talks, the bass drops out and the drums duck.
func groove(bars: Int, rapBar: Int, rap: [Frame], rapText: String) {
    let bpm = 92.0
    let s16 = 15 / bpm, barLen = 16 * s16
    let kickP = Array("X.........X..x.."), snareP = Array("....X.......X..."), hatP = Array("x.x.x.x.x.x.xxx.")
    let bassHz = [110.0, 87.31, 130.81, 98.0]
    let bassRhythm = Array("x.....x...x.....")
    struct Hit { let t: Double; let kind: Int; let acc: Double }
    var hits: [Hit] = []
    for i in 0..<(bars * 16) {
        for (k, p) in [kickP, snareP, hatP].enumerated() where p[i % 16] != "." {
            hits.append(Hit(t: Double(i) * s16, kind: k, acc: p[i % 16] == "X" ? 1 : 0.65))
        }
    }
    hits.sort { $0.t < $1.t }
    live { $0.bpm = bpm; $0.bars = bars }
    let rapStart = Double(rapBar) * barLen
    let end = Double(bars) * barLen
    var t = 0.0, next = 0, rapping = false
    var ringing: [Hit] = []
    let start = mach_absolute_time()
    while t < end && !stopRequested {
        if (skipRequested && !rapping) || jumpToCredits { break }
        while next < hits.count, hits[next].t <= t + 0.0005 {
            let h = hits[next]
            ringing.append(h)
            let when = now()
            live { if h.kind == 0 { $0.kick = when } else if h.kind == 1 { $0.snare = when } else { $0.hat = when } }
            next += 1
        }
        ringing.removeAll { t - $0.t > 0.2 }
        let i16 = Int(t / s16)
        live { $0.step = i16 % 16; $0.bar = i16 / 16 }
        if !rapping, t >= rapStart {
            rapping = true
            enter(.rap, 6, "RAP")
            caption(rapText, seconds: Double(rap.count) * hop)
        }
        var frame: Frame?
        if t >= rapStart { let idx = Int((t - rapStart) / hop); if idx < rap.count { frame = rap[idx] } }
        let talking = (frame?.level ?? 0) > 0
        let bass = bassHz[(i16 / 16) % bassHz.count]
        var carrier = bass
        if let f = frame, talking, f.voiced { carrier = f.f0 }
        var tones: [(hz: Double, amp: Double)] = []
        var step = 1 / carrier
        if let f = frame, talking {
            if f.voiced {
                for v in voiceTones(f) { tones.append((v.hz, Double(f.level) * v.amp)) }
                live { $0.f0 = f.f0; $0.f1 = f.formants[0]; $0.f2 = f.formants[1] }
            } else {
                step = 0.004
                for _ in 0..<2 { tones.append((Double.random(in: 2700...4300), Double(f.level) * 0.4)) }
            }
        } else {
            let pos = i16 % 16
            let lastHit = (0...pos).last { bassRhythm[$0] != "." } ?? 0
            let age = t - Double((i16 / 16) * 16 + lastHit) * s16
            let env = (age < 0.01 ? age / 0.01 : 1) * (0.25 + 0.75 * exp(-age * 7))
            for (target, w) in [(880.0, 0.6), (1320.0, 0.4)] {
                tones.append((max(1, (target / bass).rounded()) * bass, 0.45 * env * w))
            }
        }
        for h in ringing {
            let age = t - h.t
            let duck = talking ? [0.4, 0.25, 0.0][h.kind] : 1.0
            switch h.kind {
            case 0 where age < 0.14:
                tones.append((150 + 850 * exp(-age / 0.018), duck * 0.9 * h.acc * 1.3 * exp(-age / 0.05)))
            case 1 where age < 0.16:
                let e = duck * 0.9 * h.acc * exp(-age / 0.045)
                tones.append((Double.random(in: 1300...3800), e * 0.55))
                tones.append((Double.random(in: 1300...3800), e * 0.45))
            case 2 where age < 0.05 && duck > 0:
                tones.append((3951, 0.9 * h.acc * 0.55 * exp(-age / 0.012)))
            default: break
            }
        }
        if next < hits.count {
            let dt = hits[next].t - t
            if dt > 0.0035, dt < step { step = dt }
        }
        tones.sort { $0.amp > $1.amp }
        let use = Array(tones.prefix(6))
        let total = use.reduce(0) { $0 + $1.amp }
        if total > 0.01 { play(use, ms: step * 1000, level: Float(min(1, total))) }
        t += step
        waitUntil(start + UInt64(t * ticksPerSecond))
    }
    live { $0.step = -1; $0.f0 = 0; $0.f1 = 0; $0.f2 = 0 }
}

/// Touch to play: the trackpad as an instrument. Slide for pitch (snapped to the motor's cleanest notes, with a
/// glide), move up for more vibrato, press with more of your finger for louder.
func touchToPlay() {
    guard startTouch() else { live { $0.touchMissed = true }; pause(1.5); return }
    defer { stopTouch() }
    live { $0.touchWaitUntil = now() + 8 }
    let waitEnd = now() + 8
    while now() < waitEnd && !interrupted() && !contact.down { usleep(5000) }
    guard contact.down else { live { $0.touchMissed = true }; pause(1.5); return }
    let endAt = now() + 12
    live { $0.touchSeen = true; $0.touchEnds = endAt }
    let scale = ["G5", "A5", "B5", "C6", "E6", "F6", "G6", "A6", "B6", "C7"].map(hz)
    var current = scale[4]
    var lastDown = false, downAt = 0.0
    while now() < endAt && !interrupted() {
        let c = contact
        live { $0.touchDown = c.down; if c.down { $0.touchX = Double(c.x); $0.touchY = Double(c.y) } }
        guard c.down else { lastDown = false; usleep(3000); continue }
        if !lastDown { downAt = now() }
        lastDown = true
        let idx = min(scale.count - 1, max(0, Int((Double(c.x) * Double(scale.count)).rounded(.down))))
        let target = scale[idx]
        current *= pow(target / current, 0.3)
        let age = now() - downAt
        let depth = 0.05 + 0.45 * Double(max(0, min(1, c.y)))
        let f = current * pow(2, depth * sin(2 * .pi * 6 * age) / 12)
        let level = min(1, max(0.5, 0.3 + Double(c.size) * 0.8))
        let seg = max(1, (0.02 * f).rounded()) / f
        let t0 = mach_absolute_time()
        play([(f, 1)], ms: seg * 1000, level: Float(level))
        live { $0.noteName = noteName(f) }
        waitUntil(t0 + UInt64(seg * ticksPerSecond))
    }
    live { $0.touchDown = false }
}

func noteName(_ f: Double) -> String {
    let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    let midi = Int((69 + 12 * log2(f / 440)).rounded())
    return names[(midi % 12 + 12) % 12] + String(midi / 12 - 1)
}

/// A sparkle to close: an arpeggio up, then the motor's purest note.
func sparkle() {
    for n in ["A5", "C6", "E6", "A6", "C7"] where !stopRequested {
        let f = hz(n)
        let seg = (0.07 * f).rounded() / f
        play([(f, 1)], ms: seg * 1000, level: 0.9)
        let end = mach_absolute_time() + UInt64(seg * ticksPerSecond)
        waitUntil(end)
    }
    let start = mach_absolute_time()
    var t = 0.0
    while t < 0.6 && !stopRequested {
        let seg = (0.02 * 3951).rounded() / 3951
        play([(3951, 1)], ms: seg * 1000, level: Float(exp(-t / 0.18)))
        t += seg
        waitUntil(start + UInt64(t * ticksPerSecond))
    }
}

/// Lines to try in Say anything, shown one at a time in the empty box. Tab types the one showing.
let saySuggestions = ["can you hear me?", "please stop clicking me", "this is not a speaker", "nobody believes me",
                      "i live under the glass", "hello from the trackpad"]
func saySuggestion(at t: Double) -> String { saySuggestions[Int(t / 3) % saySuggestions.count] }

/// Say anything: you type a line and the trackpad says it. Up to five lines; return on an empty line or esc
/// goes to the credits, and so do 25 seconds without typing.
func sayAnything() {
    for _ in 0..<5 where !stopRequested && !jumpToCredits {
        live { $0.inputActive = true; $0.inputText = ""; $0.inputSubmitted = false; $0.sayStatus = "typing"; $0.caption = "" }
        var lastChange = now(), lastText = ""
        while !stopRequested && !jumpToCredits {
            let st = snapshot()
            if st.inputSubmitted || st.inputDone { break }
            if st.inputText != lastText { lastText = st.inputText; lastChange = now() }
            if now() - lastChange > 25 { live { $0.inputDone = true }; break }
            usleep(20_000)
        }
        let st = snapshot()
        live { $0.inputActive = false }
        let text = st.inputText.trimmingCharacters(in: .whitespaces)
        if st.inputDone || text.isEmpty || stopRequested || jumpToCredits { break }
        live { $0.sayStatus = "preparing" }
        let frames = render(text)
        live { $0.sayStatus = "speaking"; $0.sayCount += 1 }
        talk(frames, text: text)
        pause(0.6)
    }
    live { $0.inputActive = false }
}

// MARK: - Terminal

var savedTermios = termios()
var terminalTaken = false
/// Where the show draws. While it runs, stdout and stderr point at /dev/null, because MultitouchSupport
/// prints its own debug lines ("Recognized family…") when touch tracking starts.
var outFD = STDOUT_FILENO
var savedOut: Int32 = -1, savedErr: Int32 = -1
func silenceOthers() {
    fflush(stdout); fflush(stderr)
    savedOut = dup(STDOUT_FILENO); savedErr = dup(STDERR_FILENO)
    outFD = savedOut
    let null = open("/dev/null", O_WRONLY)
    dup2(null, STDOUT_FILENO); dup2(null, STDERR_FILENO); close(null)
}
func unsilence() {
    guard savedOut >= 0 else { return }
    fflush(stdout); fflush(stderr)
    dup2(savedOut, STDOUT_FILENO); dup2(savedErr, STDERR_FILENO)
    close(savedOut); close(savedErr)
    savedOut = -1; savedErr = -1; outFD = STDOUT_FILENO
}
func out(_ s: String) {
    let bytes = Array(s.utf8)
    let count = bytes.count
    bytes.withUnsafeBytes { buf in
        var off = 0
        while off < count {
            let n = write(outFD, buf.baseAddress! + off, count - off)
            if n <= 0 { break }
            off += n
        }
    }
}
func takeTerminal() {
    terminalTaken = true
    silenceOthers()
    tcgetattr(STDIN_FILENO, &savedTermios)
    var t = savedTermios
    t.c_lflag &= ~tcflag_t(ICANON | ECHO)
    tcsetattr(STDIN_FILENO, TCSANOW, &t)
    out("\u{1B}[?1049h\u{1B}[?25l\u{1B}[?1000h\u{1B}[?1002h\u{1B}[?1006h" + fillScreen())
}
func restoreTerminal() {
    guard terminalTaken else { return }
    terminalTaken = false
    out("\u{1B}[?1006l\u{1B}[?1002l\u{1B}[?1000l\u{1B}[0m\u{1B}[2J\u{1B}[?25h\u{1B}[?1049l")
    unsilence()
    tcsetattr(STDIN_FILENO, TCSANOW, &savedTermios)
}
/// Paints the whole terminal in the theme's background (not just the show's 80×24 block), so the show sits
/// centred on one page however big the window is.
func fillScreen() -> String {
    let size = terminalSize()
    let row = String(repeating: " ", count: size.w)
    var s = "\u{1B}[0m" + screenBackground + "\u{1B}[2J"
    for y in 0..<size.h { s += "\u{1B}[\(y + 1);1H" + row }
    return s
}

func terminalSize() -> (w: Int, h: Int) {
    var ws = winsize()
    if ioctl(outFD, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0 { return (Int(ws.ws_col), Int(ws.ws_row)) }
    return (80, 24)
}

struct Cell: Equatable { var ch: Character = " "; var fg: UInt8 = 250; var bg: UInt8 = 16; var bold = false }

/// Colours are chosen as xterm 256-colour indexes but sent as exact 24-bit RGB, so a terminal's own theme
/// (light themes remap the palette) can't change them: black stays black.
var rgbTable: [String] = (0..<256).map { n -> String in
    let v: (Int, Int, Int)
    if n < 16 {
        let base = [(0, 0, 0), (128, 0, 0), (0, 128, 0), (128, 128, 0), (0, 0, 128), (128, 0, 128), (0, 128, 128), (192, 192, 192),
                    (128, 128, 128), (255, 0, 0), (0, 255, 0), (255, 255, 0), (0, 0, 255), (255, 0, 255), (0, 255, 255), (255, 255, 255)]
        v = base[n]
    } else if n >= 232 {
        let g = 8 + (n - 232) * 10
        v = (g, g, g)
    } else {
        let c = n - 16
        let f = { (x: Int) in x == 0 ? 0 : 55 + x * 40 }
        v = (f(c / 36), f((c / 6) % 6), f(c % 6))
    }
    return "\(v.0);\(v.1);\(v.2)"
}
var screenBackground = "\u{1B}[48;2;0;0;0m"
var lightTheme = false

/// Mono: black on off-white (default), or `--dark` for white on black. Greys run between the two.
func applyTheme(light: Bool) {
    lightTheme = light
    let paper = light ? (246, 245, 241) : (0, 0, 0)
    let ink = light ? (12, 12, 12) : (255, 255, 255)
    func str(_ c: (Int, Int, Int)) -> String { "\(c.0);\(c.1);\(c.2)" }
    func mix(_ u: Double) -> (Int, Int, Int) {
        (Int(Double(paper.0) + Double(ink.0 - paper.0) * u), Int(Double(paper.1) + Double(ink.1 - paper.1) * u),
         Int(Double(paper.2) + Double(ink.2 - paper.2) * u))
    }
    for n in 232...255 { rgbTable[n] = str(mix(0.05 + 0.95 * Double(n - 232) / 23)) }
    rgbTable[16] = str(paper)
    screenBackground = "\u{1B}[48;2;\(str(paper))m"
}

final class Canvas {
    let w = 80, h = 24
    var cells = [Cell](repeating: Cell(), count: 80 * 24)
    func clear() { for i in cells.indices { cells[i] = Cell() } }
    func put(_ x: Int, _ y: Int, _ ch: Character, _ fg: UInt8, bg: UInt8 = 16, bold: Bool = false) {
        guard x >= 0, y >= 0, x < w, y < h else { return }
        cells[y * w + x] = Cell(ch: ch, fg: fg, bg: bg, bold: bold)
    }
    func text(_ x: Int, _ y: Int, _ s: String, _ fg: UInt8, bg: UInt8 = 16, bold: Bool = false) {
        var i = x
        for c in s { put(i, y, c, fg, bg: bg, bold: bold); i += 1 }
    }
    func centered(_ y: Int, _ s: String, _ fg: UInt8, bold: Bool = false) { text((w - s.count) / 2, y, s, fg, bold: bold) }
    /// What the terminal is showing now, to send only the cells that changed.
    var shown: [Cell]?
    func changes(originX: Int, originY: Int) -> String {
        var s = ""
        var pen: Cell?
        var writeAt = -1
        for i in 0..<(w * h) {
            let c = cells[i]
            if let shown, shown[i] == c { continue }
            if writeAt != i { s += "\u{1B}[\(originY + i / w + 1);\(originX + i % w + 1)H" }
            if pen == nil || pen!.bold != c.bold { s += c.bold ? "\u{1B}[1m" : "\u{1B}[22m" }
            if pen == nil || pen!.fg != c.fg { s += "\u{1B}[38;2;\(rgbTable[Int(c.fg)])m" }
            if pen == nil || pen!.bg != c.bg { s += "\u{1B}[48;2;\(rgbTable[Int(c.bg)])m" }
            s.append(c.ch)
            pen = c
            writeAt = (i % w == w - 1) ? -1 : i + 1
        }
        shown = cells
        return s.isEmpty ? "" : s + "\u{1B}[0m"
    }

}

// MARK: - Look
// Every screen: "a90.com presents", the slanted ASCII NO SPEAKER logo with "trackpad" under it, the current part's
// visual, a status bar (part, motor frequency, speaker state) and a scroller. Black on off-white by default.

let inkC: UInt8 = 255, bodyC: UInt8 = 251, midC: UInt8 = 247, dimC: UInt8 = 243, ruleC: UInt8 = 240, faintC: UInt8 = 236
let paperC: UInt8 = 16

func typed(_ s: String, since: Double, cps: Double, at t: Double) -> String { String(s.prefix(max(0, Int((t - since) * cps)))) }
func dots(_ label: String, _ value: String, width: Int) -> String {
    label + " " + String(repeating: ".", count: max(1, width - label.count - value.count - 2)) + " "
}

// ASCII lettering: thin slanted strokes that look right at any line spacing.
let asciiLogo = [
    "    _   __ ____      _____  ____   ______ ___     __ __  ______ ____",
    "   / | / // __ \\    / ___/ / __ \\ / ____//   |   / //_/ / ____// __ \\",
    "  /  |/ // / / /    \\__ \\ / /_/ // __/  / /| |  / ,<   / __/  / /_/ /",
    " / /|  // /_/ /    ___/ // ____// /___ / ___ | / /| | / /___ / _, _/",
    "/_/ |_/ \\____/    /____//_/    /_____//_/  |_|/_/ |_|/_____//_/ |_|",
]
let logoWidth = asciiLogo.map(\.count).max() ?? 0
let slantGlyphs: [Character: [String]] = [
    "0": ["   ____ ", "  / __ \\", " / / / /", "/ /_/ / ", "\\____/  "],
    "1": ["   ___", "  <  /", "  / / ", " / /  ", "/_/   "],
    "2": ["   ___ ", "  |__ \\", "  __/ /", " / __/ ", "/____/ "],
    "3": ["   _____", "  |__  /", "   /_ < ", " ___/ / ", "/____/  "],
    "4": ["   __ __", "  / // /", " / // /_", "/__  __/", "  /_/   "],
    "5": ["    ______", "   / ____/", "  /___ \\  ", " ____/ /  ", "/_____/   "],
    "6": ["   _____", "  / ___/", " / __ \\ ", "/ /_/ / ", "\\____/  "],
    "7": [" _____", "/__  /", "  / / ", " / /  ", "/_/   "],
    "8": ["   ____ ", "  ( __ )", " / __  |", "/ /_/ / ", "\\____/  "],
    "9": ["   ____ ", "  / __ \\", " / /_/ /", " \\__, / ", "/____/  "],
    "H": ["    __  __", "   / / / /", "  / /_/ / ", " / __  /  ", "/_/ /_/   "],
    "z": ["      ", " ____ ", "/_  / ", " / /_ ", "/___/ "],
    " ": ["   ", "   ", "   ", "   ", "   "],
]
/// The lockup: NO SPEAKER, a row of air, then a rule as wide as the logo with the description on the left and
/// "trackpad" on the right:  ─  haptic voice synthesis  ───────  trackpad  ─
let logoTag = "trackpad"
let logoTagColumn = logoWidth - 3 - logoTag.count
func logoLockup() -> [String] { asciiLogo + ["", String(repeating: " ", count: logoTagColumn) + logoTag] }
func drawLogo(_ cv: Canvas, y: Int) {
    let x0 = (80 - logoWidth) / 2
    for (i, line) in asciiLogo.enumerated() { cv.text(x0, y + i, line, inkC, bold: true) }
    let row = y + asciiLogo.count + 1
    for x in x0..<(x0 + logoWidth) { cv.put(x, row, "─", dimC) }
    cv.text(x0 + 1, row, "  haptic voice synthesis  ", midC)
    cv.text(x0 + logoTagColumn - 2, row, "  " + logoTag + "  ", inkC, bold: true)
}
func drawSlant(_ cv: Canvas, _ text: String, y: Int, color: UInt8 = inkC) {
    var rows = [String](repeating: "", count: 5)
    for ch in text { let g = slantGlyphs[ch] ?? slantGlyphs[" "]!; for r in 0..<5 { rows[r] += g[r] } }
    let w = rows.map(\.count).max() ?? 0
    for (i, line) in rows.enumerated() {
        for (j, ch) in line.enumerated() where ch != " " { cv.put((80 - w) / 2 + j, y + i, ch, color, bold: true) }
    }
}
/// Classic ASCII shading, light to dense.
let ramp: [Character] = [" ", ".", ":", "-", "=", "+", "*", "#", "%", "@"]
func shade(_ v: Double) -> Character { ramp[max(0, min(ramp.count - 1, Int(v * Double(ramp.count - 1) + 0.5)))] }
/// "[=======>        ]" style bar, inside the given width (brackets included).
func asciiBar(_ v: Double, width: Int) -> String {
    let inner = width - 2, fill = Int(max(0, min(1, v)) * Double(inner))
    return "[" + String(repeating: "=", count: max(0, fill - 1)) + (fill > 0 ? ">" : "") + String(repeating: " ", count: inner - fill) + "]"
}

/// A silver shimmer travelling along `i` (no colour).
let silver: [UInt8] = [245, 246, 247, 248, 249, 250, 251, 252, 253, 254, 255, 255, 254, 253, 252, 251, 250, 249, 248, 247, 246]
func shimmer(_ i: Int) -> UInt8 { silver[((i % silver.count) + silver.count) % silver.count] }

let scrollText = "      ·  a90.com presents  NO SPEAKER  ·    the trackpad has no speaker. every sound you hear is its haptic motor, driven through MultitouchSupport, a private macOS framework.    range: 100 to 4000 vibrations per second.    voice: two formants, retriggered on every pitch beat.    thanks for listening.    a90.com    "

// Screen memory owned by the render thread.
var rollHistory = [Int](repeating: -1, count: 62)
var trail: [(x: Double, y: Double)] = []
func remember(_ s: LiveState, _ t: Double) {
    rollHistory.removeFirst(); rollHistory.append(s.scene == .sing && t - s.lastPlay < 0.1 ? s.noteRow : -1)
    if s.scene == .touch, s.touchDown { trail.append((s.touchX, s.touchY)); if trail.count > 14 { trail.removeFirst() } }
}

func draw(_ cv: Canvas, _ s: LiveState, _ t: Double) {
    cv.clear()
    // "a90.com presents", framed by rules.
    let presents = "a90.com presents"
    let width = logoWidth, side = (width - presents.count - 4) / 2
    let header = String(repeating: "─", count: side) + "  " + presents + "  " + String(repeating: "─", count: width - presents.count - 4 - side)
    cv.centered(0, header, dimC)
    cv.text((80 - header.count) / 2 + side + 2, 0, presents, bodyC, bold: true)
    drawLogo(cv, y: 2)
    if s.scene == .intro { drawSplash(cv, s, t); return }


    switch s.scene {
    case .heart: drawHeart(cv, s, t)
    case .sweep: drawSweep(cv, s, t)
    case .talk: drawTalk(cv, s, t)
    case .sing: drawSing(cv, s, t)
    case .beat, .rap: drawBeat(cv, s, t)
    case .yourTurn: drawYourTurn(cv, s, t)
    case .touch: drawTouch(cv, s, t)
    case .say: drawSay(cv, s, t)
    case .outro: drawOutro(cv, s, t)
    default: break
    }

    // Status bar: the part, the motor, and the proof.
    let badge = String(format: " %02d/%02d ", s.part, partCount)
    cv.text(1, 21, badge, paperC, bg: inkC, bold: true)
    cv.text(1 + badge.count + 1, 21, s.partName, inkC, bold: true)
    let active = t - s.lastPlay < 0.08
    cv.text(24, 21, "motor", dimC)
    cv.text(30, 21, active ? String(format: "%4.0f hz", s.hz) : "idle", active ? inkC : dimC, bold: active)
    cv.text(38, 21, asciiBar(active ? s.level : 0, width: 10), bodyC)
    if let muted = s.muted {
        let chip = muted ? " SPEAKERS MUTED " : " SPEAKERS ON · MUTE "
        let blink = !muted && Int(t * 2.5) % 2 == 0
        cv.text(79 - chip.count, 21, chip, blink ? inkC : paperC, bg: blink ? faintC : inkC, bold: true)
    }
    cv.text(2, 22, "space skip · q end", faintC)
    // Scroller.
    let chars = Array(scrollText)
    for x in 0..<80 {
        let c = chars[(x + marquee) % chars.count]
        cv.put(x, 23, c, shimmer((x + marquee) / 2), bold: true)
    }
}

func drawSplash(_ cv: Canvas, _ s: LiveState, _ t: Double) {
    let x = 10, done = s.stepDone
    cv.text(x, 11, "$", midC); cv.text(x + 2, 11, typed("./nospeaker", since: s.started, cps: 30, at: t), inkC, bold: true)
    func line(_ y: Int, _ label: String, _ value: String) {
        let d = dots(label, value, width: 56)
        cv.text(x + 2, y, d, midC); cv.text(x + 2 + d.count, y, value, inkC, bold: true)
    }
    if done >= 1 { line(12, "loading the trackpad's haptics", mt != nil ? "ok" : "missing") }
    if done >= 2 { line(13, preferExternal ? "connecting to the external trackpad" : motorBuiltIn ? "connecting to the built-in trackpad" : "connecting to the trackpad", "ready") }
    if done >= 2 {
        let total = max(1, s.stepTotal - 2), voices = max(0, min(total, done - 2))
        if voices < total {
            let width = 28, fill = Int(Double(width) * Double(voices) / Double(total))
            let barText = String(repeating: "=", count: max(0, fill - 1)) + (fill > 0 ? ">" : "") + String(repeating: " ", count: width - fill)
            cv.text(x + 2, 14, "preparing the voice [\(barText)] \(voices)/\(total) " + ["|", "/", "-", "\\"][Int(t * 10) % 4], bodyC)
        } else {
            line(14, "preparing the voice", "ready")
        }
    }
    drawProof(cv, s, t, y: 17)
    cv.centered(19, "keep your hands off the trackpad until the end", dimC)
    let ready = s.stepTotal > 0 && done >= s.stepTotal
    cv.centered(22, ready && s.muted != true ? "space to start anyway  ·  q end" : "space skip  ·  q end", dimC)
}

/// The proof, as an inverted banner: muted, or a blinking reminder to mute.
func drawProof(_ cv: Canvas, _ s: LiveState, _ t: Double, y: Int) {
    guard let muted = s.muted else { return }
    let text = "   " + (muted ? "SPEAKERS MUTED  ·  EVERY SOUND YOU HEAR IS THE TRACKPAD" : "SPEAKERS ARE ON  ·  MUTE YOUR MAC FIRST") + "   "
    let blink = !muted && Int(t * 2.5) % 2 == 0
    cv.text((80 - text.count) / 2, y, text, blink ? inkC : paperC, bg: blink ? faintC : inkC, bold: true)
}

let heartArt = [",d88b.d88b,", "88888888888", "`Y8888888Y'", "  `Y888Y'", "    `Y'"]
func drawHeart(_ cv: Canvas, _ s: LiveState, _ t: Double) {
    let pulse = max(0, 1 - (t - s.lastPlay) / 0.35) * s.level
    let shades: [UInt8] = [236, 238, 240, 243, 246, 249, 252, 255]
    let color = shades[min(shades.count - 1, Int(pulse * Double(shades.count - 1) + 0.5))]
    for (y, row) in heartArt.enumerated() { cv.text(34, 11 + y, row, color, bold: pulse > 0.3) }
    cv.centered(19, "waking up the motor", pulse > 0.3 ? inkC : dimC, bold: pulse > 0.3)
}

func xForHz(_ f: Double) -> Int { 3 + Int(log(max(100, min(4000, f)) / 100) / log(40) * 73) }

func drawSweep(_ cv: Canvas, _ s: LiveState, _ t: Double) {
    let f = t - s.lastPlay < 0.1 ? s.hz : 0
    drawSlant(cv, f > 0 ? String(Int(f)) + " Hz" : "100 Hz", y: 10)
    // A live wave: more cycles as the pitch climbs.
    let levels: [Character] = ["_", ".", "-", "~", "^"]
    let cycles = 1 + 22 * log(max(100, f) / 100) / log(40)
    for x in 0..<76 {
        let v = f > 0 ? sin(2 * .pi * cycles * Double(x) / 76 - t * 12) : 0
        cv.put(2 + x, 16, f > 0 ? levels[min(4, Int((v + 1) / 2 * 4.99))] : "-", f > 0 ? shimmer(x / 3 + Int(t * 10)) : faintC, bold: true)
    }
    // Ruler, 100 Hz to 4 kHz (log), with a marker.
    for x in 3...76 { cv.put(x, 18, "-", faintC) }
    for (mark, name) in [(100.0, "100"), (250, "250"), (500, "500"), (1000, "1k"), (2000, "2k"), (4000, "4k")] {
        let x = xForHz(mark)
        cv.put(x, 18, "+", dimC)
        cv.text(max(2, x - name.count / 2), 19, name, midC)
    }
    if f > 0 { cv.put(xForHz(f), 17, "v", inkC, bold: true) }
}

func drawCaption(_ cv: Canvas, _ s: LiveState, _ t: Double, y: Int) {
    let progress = min(1, (t - s.captionStart) / max(0.2, s.captionDur) * 1.15)
    let shown = String(s.caption.prefix(Int(Double(s.caption.count) * progress)))
    // A blinking caret while it types; the closing quote once the line is done.
    let caret = progress >= 1 ? "”" : Int(t * 3) % 2 == 0 ? "█" : " "
    var lines: [String] = [], line = ""
    for word in shown.split(separator: " ", omittingEmptySubsequences: false) {
        if line.count + word.count + 1 > 64 { lines.append(line); line = String(word) } else { line += line.isEmpty ? String(word) : " " + word }
    }
    lines.append(line + caret)
    // Quotes hug the words on both ends: “like this”.
    let shown2 = Array(lines.suffix(2))
    for (i, l) in shown2.enumerated() {
        if i == 0 && lines.count <= 2 { cv.text(7, y, "“", midC, bold: true) }
        cv.text(8, y + i, l, inkC, bold: true)
    }
}

func meter(_ cv: Canvas, y: Int, label: String, value: Double, lo: Double, hi: Double) {
    cv.text(6, y, label, inkC, bold: true)
    let v = value > 0 ? (value - lo) / (hi - lo) : 0
    cv.text(10, y, asciiBar(v, width: 46), bodyC)
    cv.text(57, y, value > 0 ? String(format: "%5.0f hz", value) : "    -   ", value > 0 ? inkC : dimC)
}

func drawTalk(_ cv: Canvas, _ s: LiveState, _ t: Double) {
    cv.text(6, 10, "▸ SPEAKING", inkC, bold: true)
    drawCaption(cv, s, t, y: 11)
    let on = t - s.lastPlay < 0.08
    meter(cv, y: 14, label: "F0", value: on ? s.f0 : 0, lo: 60, hi: 260)
    meter(cv, y: 15, label: "F1", value: on ? s.f1 : 0, lo: 150, hi: 1000)
    meter(cv, y: 16, label: "F2", value: on ? s.f2 : 0, lo: 600, hi: 2800)
    // The two formants as peaks on a log frequency strip.
    for x in 3...76 {
        let fx = 100 * pow(40, Double(x - 3) / 73)
        var v = 0.0
        if on {
            for (f, a) in [(s.f1, 1.0), (s.f2, 0.8)] where f > 0 { v += a * exp(-pow(log(fx / f) / 0.12, 2)) }
            v *= s.level
        }
        let c = shade(min(1, v))
        cv.put(x, 18, c == " " ? "." : c, c == " " ? faintC : inkC)
        cv.put(x, 19, "-", faintC)
    }
    cv.text(3, 20, "100", dimC); cv.text(xForHz(1000) - 1, 20, "1k", dimC); cv.text(74, 20, "4k", dimC)
    cv.text(25, 20, "two tones, one motor, no speaker", midC)
}

func drawSing(_ cv: Canvas, _ s: LiveState, _ t: Double) {
    for (i, n) in rollNotes.enumerated() {
        let y = 10 + i
        cv.text(2, y, n, s.noteRow == i ? inkC : dimC, bold: s.noteRow == i)
        for x in 6..<68 { cv.put(x, y, "·", faintC) }
    }
    for (k, row) in rollHistory.enumerated() where row >= 0 {
        let isNow = k == rollHistory.count - 1
        cv.put(6 + k, 10 + row, isNow ? "o" : "=", isNow ? inkC : shimmer(k / 3), bold: true)
    }
    cv.text(70, 11, "»", inkC, bold: true)
    cv.text(72, 11, s.noteRow >= 0 ? s.noteName : "", inkC, bold: true)
    if s.noteRow >= 0 { cv.text(70, 12, String(format: "%4.0fhz", s.hz), midC) }
    cv.centered(17, "an original hook in the motor's loudest, cleanest octave", bodyC)
    cv.centered(18, "scoops · glides · vibrato", dimC)
}

func drawBeat(_ cv: Canvas, _ s: LiveState, _ t: Double) {
    let pads: [(String, Double)] = [("KICK", s.kick), ("SNARE", s.snare), ("HAT", s.hat)]
    let rapping = s.scene == .rap
    let top = 10, height = 3
    for (i, p) in pads.enumerated() {
        let x0 = 4 + i * 25, w = 22
        let hot = t - p.1 < 0.13
        for y in top..<(top + height) {
            for x in x0..<(x0 + w) {
                let edgeY = y == top || y == top + height - 1, edgeX = x == x0 || x == x0 + w - 1
                let ch: Character = edgeY && edgeX ? "+" : edgeY ? "-" : edgeX ? "|" : " "
                cv.put(x, y, ch, hot ? paperC : ruleC, bg: hot ? inkC : paperC)
            }
        }
        cv.text(x0 + (w - p.0.count) / 2, top + 1, p.0, hot ? paperC : bodyC, bg: hot ? inkC : paperC, bold: true)
    }
    // Step sequencer.
    let lanes = [("K", "X.........X..x.."), ("S", "....X.......X..."), ("H", "x.x.x.x.x.x.xxx.")]
    let ly = 14
    for (j, lane) in lanes.enumerated() {
        cv.text(8, ly + j, lane.0, inkC, bold: true)
        for (i, ch) in lane.1.enumerated() {
            let x = 11 + i * 4
            let isStep = i == s.step
            let filled = ch != "."
            cv.text(x - 1, ly + j, filled ? " x " : " . ", isStep ? paperC : filled ? inkC : dimC, bg: isStep ? (filled ? inkC : midC) : paperC, bold: filled)
        }
    }
    if rapping {
        drawCaption(cv, s, t, y: 18)
    } else {
        cv.centered(19, String(format: "%.0f bpm  ·  bar %d/%d  ·  kick, snare, hats and bass from one motor", s.bpm, s.bar + 1, s.bars), midC)
    }
}

func drawYourTurn(_ cv: Canvas, _ s: LiveState, _ t: Double) {
    cv.centered(11, "Y O U R   T U R N", inkC, bold: true)
    drawCaption(cv, s, t, y: 14)
    cv.centered(18, "in a moment you'll play it with your finger", midC)
}

func drawTouch(_ cv: Canvas, _ s: LiveState, _ t: Double) {
    let x0 = 3, y0 = 10, w = 38, h = 11
    let edge: UInt8 = s.touchDown ? inkC : dimC
    cv.text(x0, y0, "╭" + String(repeating: "─", count: w - 2) + "╮", edge)
    for y in (y0 + 1)..<(y0 + h - 1) { cv.put(x0, y, "│", edge); cv.put(x0 + w - 1, y, "│", edge) }
    cv.text(x0, y0 + h - 1, "╰" + String(repeating: "─", count: w - 2) + "╯", edge)
    let names = ["G5", "A5", "B5", "C6", "E6", "F6", "G6", "A6", "B6", "C7"]
    for (i, n) in names.enumerated() where i % 3 == 0 { cv.text(x0 + 2 + i * 34 / names.count, y0 + h - 2, n, ruleC) }
    for (k, p) in trail.enumerated() {
        let px = x0 + 1 + Int(p.x * Double(w - 3)), py = y0 + 1 + Int((1 - p.y) * Double(h - 3))
        let isNow = k == trail.count - 1 && s.touchDown
        cv.put(px, py, isNow ? "@" : "o", isNow ? inkC : shimmer(k), bold: true)
    }
    let rx = 45
    if s.touchMissed {
        cv.text(rx, 12, "no touch, skipping", dimC)
    } else if !s.touchSeen {
        let blink = Int(t * 3) % 2 == 0
        cv.text(rx, 11, "▶ PUT A FINGER ON", blink ? inkC : midC, bold: true)
        cv.text(rx, 12, "  THE TRACKPAD", blink ? inkC : midC, bold: true)
        cv.text(rx, 14, "glide lightly, no need to click", midC)
        cv.text(rx, 16, String(format: "waiting %.0fs", max(0, s.touchWaitUntil - t)), dimC)
    } else {
        cv.text(rx, 10, "TOUCH TO PLAY", inkC, bold: true)
        cv.text(rx, 12, "slide left/right   pitch", bodyC)
        cv.text(rx, 13, "move up            vibrato", bodyC)
        cv.text(rx, 14, "glide lightly, don't click", dimC)
        let on = s.touchDown && t - s.lastPlay < 0.08
        cv.text(rx, 16, "note", dimC); cv.text(rx + 6, 16, on ? s.noteName : "-", inkC, bold: true)
        cv.text(rx + 12, 16, on ? String(format: "%4.0f hz", s.hz) : "", midC)
        cv.text(rx, 17, asciiBar(on ? s.level : 0, width: 22), bodyC)
        let left = max(0, s.touchEnds - t)
        cv.text(rx, 19, asciiBar(left / 12, width: 22), inkC)
        cv.text(rx + 22, 19, String(format: "%2.0fs", left), dimC)
    }
}

func drawSay(_ cv: Canvas, _ s: LiveState, _ t: Double) {
    cv.text(6, 10, "▸ SAY ANYTHING", inkC, bold: true)
    cv.text(6, 11, "type something and press return. it'll say it.", midC)
    // The input box.
    let w = 68, x0 = 6
    cv.text(x0, 12, "+" + String(repeating: "-", count: w - 2) + "+", s.inputActive ? bodyC : ruleC)
    cv.text(x0, 13, "|", s.inputActive ? bodyC : ruleC); cv.text(x0 + w - 1, 13, "|", s.inputActive ? bodyC : ruleC)
    cv.text(x0, 14, "+" + String(repeating: "-", count: w - 2) + "+", s.inputActive ? bodyC : ruleC)
    if s.inputActive {
        let caret = Int(t * 2.5) % 2 == 0 ? "_" : " "
        let shown = String(s.inputText.suffix(w - 6))
        cv.text(x0 + 2, 13, ">", midC)
        cv.text(x0 + 4, 13, shown + caret, inkC, bold: true)
        if s.inputText.isEmpty {
            cv.text(x0 + 6, 13, "try: " + saySuggestion(at: t), dimC)
            cv.text(x0 + w - 3 - 13, 13, "tab to use it", faintC)
        }
    }
    switch s.sayStatus {
    case "preparing":
        cv.text(6, 16, "preparing the voice " + ["|", "/", "-", "\\"][Int(t * 10) % 4], midC)
    case "speaking":
        drawCaption(cv, s, t, y: 16)
    default:
        if s.sayCount > 0 { cv.text(6, 16, "type another one, or finish below", midC) }
    }
    let finish = "when you're done, press  ESC  to see the credits"
    cv.text(6, 19, finish, inkC, bold: true)
    if let r = finish.range(of: " ESC ") {
        cv.text(6 + finish.distance(from: finish.startIndex, to: r.lowerBound), 19, " ESC ", paperC, bg: inkC, bold: true)
    }
    cv.text(6 + finish.count + 2, 19, "· return says it", dimC)
}

func drawOutro(_ cv: Canvas, _ s: LiveState, _ t: Double) {
    let rows: [(String, String)] = [
        ("code · sound · design", "a90"), ("web", "a90.com"),
        ("speakers used", "0"), ("vibrations", NumberFormatter.localizedString(from: NSNumber(value: s.actuations), number: .decimal)),
        ("runtime", String(format: "%.1f s", t - s.started)),
    ]
    cv.centered(10, "C R E D I T S", inkC, bold: true)
    for (i, r) in rows.enumerated() {
        let d = dots(r.0, r.1, width: 52)
        cv.text(14, 12 + i, d, dimC)
        cv.text(14 + d.count, 12 + i, r.1, inkC, bold: true)
    }
    if s.waitingForKey {
        let line = "follow @codycollier for more  ·  press  F  to open"
        let x = (80 - line.count) / 2
        cv.text(x, 18, line, inkC, bold: true)
        if let f = line.range(of: " F ") {
            cv.text(x + line.distance(from: line.startIndex, to: f.lowerBound), 18, " F ", paperC, bg: inkC, bold: true)
        }
        if t - s.followOpenedAt < 2.5 {
            cv.centered(19, "opened x.com/codycollier in your browser", bodyC)
        } else {
            let blink = Int(t * 2) % 2 == 0
            cv.centered(19, "any other key exits", blink ? midC : dimC)
        }
    } else {
        cv.centered(19, "thanks for listening", dimC)
    }
}

var renderRunning = false
/// The scroller's position: one character per step, stepped by the frame clock so every step is even.
var marquee = 0
var lastMutePoll = -9.0
func startRenderer() {
    renderRunning = true
    let th = Thread {
        let cv = Canvas()
        var lastSize = (w: 0, h: 0)
        var frameCount = 0
        var next = now()
        while renderRunning {
            let t = now()
            frameCount += 1
            let s = snapshot()
            // Screen memory: piano roll and touch trail.
            remember(s, t)
            if t - lastMutePoll > 0.5 { lastMutePoll = t; let m = speakersMuted(); live { $0.muted = m } }
            let size = terminalSize()
            var prefix = ""
            if size != lastSize { prefix = fillScreen(); lastSize = size; cv.shown = nil }
            draw(cv, s, t)
            let frame = prefix + cv.changes(originX: max(0, (size.w - 80) / 2), originY: max(0, (size.h - 24) / 2))
            if !frame.isEmpty { out(frame) }
            // A steady frame clock: 24 fps while playing (the scroller steps every other frame, 12 chars/s),
            // 8 fps while waiting on the credits (one step a frame).
            let period = s.waitingForKey ? 0.125 : 1.0 / 24
            if s.waitingForKey || frameCount % 2 == 0 { marquee += 1 }
            next += period
            let wait = next - now()
            if wait > 0 { usleep(useconds_t(wait * 1e6)) } else { next = now() }
        }
    }
    th.qualityOfService = .userInitiated
    th.start()
}
func stopRenderer() { renderRunning = false; usleep(60_000) }

/// True when a byte is ready on stdin within `ms` milliseconds.
func waitForInput(ms: Int) -> Bool {
    var fds = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
    return poll(&fds, 1, Int32(ms)) > 0
}

func startKeys() {
    let th = Thread {
        var c: UInt8 = 0
        while !stopRequested {
            guard read(STDIN_FILENO, &c, 1) == 1 else { usleep(10_000); continue }
            // Typing a line for it to say: every key is text, except return, backspace, tab and esc.
            if snapshot().inputActive {
                if c == 27 {
                    if waitForInput(ms: 30) {   // a sequence (scroll, arrow): drop it
                        var b: UInt8 = 0, first = true
                        while waitForInput(ms: 30), read(STDIN_FILENO, &b, 1) == 1 {
                            if first { first = false; if b == UInt8(ascii: "[") || b == UInt8(ascii: "O") { continue } }
                            if (0x40...0x7E).contains(b) { break }
                        }
                    } else {
                        live { $0.inputDone = true }
                    }
                } else if c == 13 || c == 10 {
                    live { $0.inputSubmitted = true }
                } else if c == 9 {
                    let suggestion = saySuggestion(at: now())
                    live { if $0.inputText.isEmpty { $0.inputText = suggestion } }
                } else if c == 127 || c == 8 {
                    live { if !$0.inputText.isEmpty { $0.inputText.removeLast() } }
                } else if (32...126).contains(c) {
                    let ch = Character(UnicodeScalar(c))
                    live { if $0.inputText.count < 70 { $0.inputText.append(ch) } }
                }
                continue
            }
            if c == 27 {
                // Esc alone quits; Esc followed quickly by "[" or "O" is a sequence (a scroll, a click, an
                // arrow key): read it to its end and ignore it.
                guard waitForInput(ms: 30) else { requestEnd(); continue }
                var next: UInt8 = 0
                guard read(STDIN_FILENO, &next, 1) == 1 else { continue }
                if next == UInt8(ascii: "[") || next == UInt8(ascii: "O") {
                    var b: UInt8 = 0
                    while waitForInput(ms: 30), read(STDIN_FILENO, &b, 1) == 1 { if (0x40...0x7E).contains(b) { break } }
                }
                continue
            }
            // On the credits, F opens the X profile and stays put; any other key exits.
            if c == UInt8(ascii: "f") || c == UInt8(ascii: "F"), snapshot().waitingForKey {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                p.arguments = ["https://x.com/codycollier"]
                try? p.run()
                let at = now()
                live { $0.followOpenedAt = at }
                continue
            }
            keyPressed = true
            if c == UInt8(ascii: "q") || c == UInt8(ascii: "Q") { requestEnd() }
            if c == UInt8(ascii: " ") || c == UInt8(ascii: "s") { skipRequested = true }
        }
    }
    th.start()
}

// MARK: - The show

func show(visuals: Bool) {
    let say = { (s: String) in if !visuals { print(s) } }
    live { $0.started = now() }
    if visuals { takeTerminal(); startKeys(); startRenderer() }
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)

    // 1. Intro: what's about to happen, while the voice is prepared (a real loading bar).
    enter(.intro, 1, "LOADING")
    say("a90.com presents NO SPEAKER. Your trackpad doesn't have one. In a moment it's going to talk.")
    let introStart = now()
    let rapLine = "No speaker. No wires. Just a motor and a beat."
    let turnLine = "Your turn. Be gentle."
    let byeLine = "Okay. Back to clicking."
    let greeting = greetingLine()
    let phrases = [greeting, rapLine, turnLine, byeLine]
    let steps = 2 + phrases.count
    func progress(_ done: Int, _ label: String) {
        live { $0.stepDone = done; $0.stepTotal = steps }
    }
    progress(0, "opening MultitouchSupport.framework")
    pause(0.6)
    progress(1, "connecting to the trackpad")
    pause(0.5)
    var voices: [String: [Frame]] = [:]
    for (i, line) in phrases.enumerated() where !stopRequested {
        progress(2 + i, "preparing the voice \(i + 1)/\(phrases.count)")
        voices[line] = render(line)
    }
    progress(steps, "ready")
    pause(max(0.6, 4.0 - (now() - introStart)))
    // The proof is the point: hold here until the speakers are muted (space starts anyway; 15 s at most).
    if visuals {
        let holdUntil = now() + 15
        while speakersMuted() == false && !interrupted() && now() < holdUntil { usleep(100_000) }
        if speakersMuted() == true { live { $0.muted = true }; pause(1.2) }
        skipRequested = false
    }

    // 2. It wakes up: a heartbeat, no words yet.
    if !stopRequested && !jumpToCredits { enter(.heart, 2, "WAKING UP"); pause(0.3); heartbeat() }
    // 3. Its first words: hello, who it is, what it knows (the reveal).
    if !stopRequested && !jumpToCredits { enter(.talk, 3, "FIRST WORDS"); say("“\(greeting)”"); pause(0.4); talk(voices[greeting]!, text: greeting); pause(0.9) }
    // 4. How: the sweep.
    if !stopRequested && !jumpToCredits { enter(.sweep, 4, "SWEEP"); say("sweep 100 Hz → 4 kHz"); pause(0.3); sweep(); pause(0.4) }
    // 5. Melody.
    if !stopRequested && !jumpToCredits { enter(.sing, 5, "MELODY"); say("♪ melody"); pause(0.4); sing(); pause(0.5) }
    // 6. Beat, then the rap over it.
    if !stopRequested && !jumpToCredits {
        enter(.beat, 6, "BEAT"); say("beat · then rap: “\(rapLine)”")
        groove(bars: 4, rapBar: 2, rap: voices[rapLine]!, rapText: rapLine); pause(0.5)
    }
    // 7. Your turn.
    if !stopRequested && !jumpToCredits { enter(.yourTurn, 7, "YOUR TURN"); say("“\(turnLine)”"); pause(0.3); talk(voices[turnLine]!, text: turnLine); pause(0.4) }
    // 8. Touch to play.
    if !stopRequested && !jumpToCredits { enter(.touch, 8, "TOUCH TO PLAY"); say("touch the trackpad: slide for pitch (12 s)"); touchToPlay() }
    // 9. Say anything (only with the screen: it needs typing).
    if !stopRequested && !jumpToCredits && visuals { enter(.say, 9, "SAY ANYTHING"); sayAnything() }
    // 10. Outro.
    if !stopRequested {
        jumpToCredits = false
        inCredits = true
        enter(.outro, 10, "OUTRO")
        talk(voices[byeLine] ?? render(byeLine), text: byeLine)
        live { $0.scene = .outro }
        sparkle()
        if visuals {
            keyPressed = false
            live { $0.waitingForKey = true }
            while !keyPressed && !stopRequested { usleep(20_000) }
        } else {
            pause(1.0)
        }
    }

    let s = snapshot()
    if visuals { stopRenderer(); restoreTerminal() }
    signOff(seconds: Int(now() - s.started), actuations: s.actuations)
}

func signOff(seconds: Int, actuations: Int) {
    // The sign-off: the logo stays in their terminal as a souvenir, with what to run next.
    // Plain bold and dim only, so it reads in any terminal theme.
    let esc = "\u{1B}["
    let vibrations = NumberFormatter.localizedString(from: NSNumber(value: actuations), number: .decimal)
    var me = CommandLine.arguments[0].contains("/") ? CommandLine.arguments[0] : "nospeaker"
    let home = NSHomeDirectory()
    if me.hasPrefix(home + "/") { me = "~" + me.dropFirst(home.count) }
    print("")
    let lockup = logoLockup()
    for (i, line) in lockup.enumerated() { print("  " + (i < asciiLogo.count ? "\(esc)1m" : "\(esc)2m") + line + "\(esc)0m") }
    print("")
    print("  \(esc)1m\(seconds / 60):" + String(format: "%02d", seconds % 60) + "\(esc)0m  ·  \(esc)1m\(vibrations)\(esc)0m vibrations  ·  \(esc)1m0\(esc)0m speakers used")
    print("  more        \(esc)1mx.com/codycollier\(esc)0m")
    print("  play again  \(esc)2m\(me)\(esc)0m")
    print("  say a line  \(esc)2m\(me) \"hello there\"\(esc)0m")
    print("")
}

// MARK: - Main

var args = Array(CommandLine.arguments.dropFirst())
/// The value after `flag` (and removes both), or nil if the flag isn't there. A flag with no value is a mistake.
func option(_ flag: String, example: String) -> String? {
    guard let i = args.firstIndex(of: flag) else { return nil }
    guard i + 1 < args.count, !args[i + 1].hasPrefix("-") else { usageError("\(flag) needs a value, like: \(flag) \(example)") }
    let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
}
func flag(_ f: String) -> Bool { if let i = args.firstIndex(of: f) { args.remove(at: i); return true }; return false }

if flag("--help") || flag("-h") {
    print("""
    NO SPEAKER · a90.com presents
    Your MacBook's trackpad has no speaker. This makes it talk anyway, through its haptic motor.

      nospeaker                         the show (space skips a part, q goes to the end)
      nospeaker "any words"             just say something
      nospeaker --sweep                 a rising tone, 100 Hz to 4 kHz
      nospeaker --valkyries             play Ride of the Valkyries on the trackpad
      nospeaker --scifi                 play sci-fi computer sounds on the trackpad
      nospeaker --scifi-low             play low-frequency crunchy sci-fi PC sounds
      nospeaker --v8                    play an old muscle V8 engine idle & rev demo
      nospeaker --v8-live               stream live V8 engine controlled via stdin
      nospeaker --engine-live           stream any engine profile controlled via stdin
      --engine <id>                     engine id (muscle-v8, bmw-b48, gallardo-1, gallardo-2, ...)
      --idle <hz>                       starting idle frequency in Hz (default 58)
      --sensors [--json]                probe Lid Angle, Touch contacts, and SPU IMU
      --sensors-stream                  stream live Lid, Touch, and IMU telemetry as NDJSON
      --lab <airlock|safe|level|radar|accordion|typewriter>  interactive BotLab mode
      --calibrate                       98–3951 Hz sweep saving mic peaks to V8Deck/resonance.json
      --imu-bridge                      stream AppleSPUHIDDevice reports to ~/.v8deck/imu.sock (sudo)
      --companion <eve|walle|duo>       interactive touch + lid companion on CLI
      signal <build-ok|build-fail|needs-input|tick>  short everyday haptic signals
      --voice Daniel                    any voice from `say -v '?'`
      --dark                            white on black instead of black on white
      --plain                           no visuals
      --external                        play through an external Magic Trackpad

    Mute your Mac: it still talks. Put it on a table, and keep your hands off the trackpad until it asks.
    a90.com · x.com/codycollier
    """)
    exit(0)
}

voiceName = option("--voice", example: "Daniel")
if let v = voiceName, !voiceExists(v) {
    fail("There's no voice called \"\(v)\" on this Mac.\nList the voices you have with: say -v '?'", headline: "nospeaker can't use that voice.", code: 64)
}
applyTheme(light: !flag("--dark"))
let plain = flag("--plain")
let jsonOut = flag("--json")
let wantsSweep = flag("--sweep")
let wantsValkyries = flag("--valkyries")
let wantsScifi = flag("--scifi")
let wantsScifiLow = flag("--scifi-low")
let wantsV8 = flag("--v8")
let wantsV8Live = flag("--v8-live")
let wantsEngineLive = flag("--engine-live")
let wantsSensors = flag("--sensors")
let wantsSensorsStream = flag("--sensors-stream")
let wantsGyroPad = flag("--gyro-pad")
let labOpt = option("--lab", example: "safe")
let wantsCalibrate = flag("--calibrate")
let wantsImuBridge = flag("--imu-bridge")
let companionOpt = option("--companion", example: "duo")
let engineOpt = option("--engine", example: "muscle-v8") ?? "muscle-v8"
let idleOpt = option("--idle", example: "58")
let initialIdleHz = idleOpt.flatMap(Double.init) ?? 58.0
preferExternal = flag("--external")
if let unknown = args.first(where: { $0.hasPrefix("-") }) { usageError("\"\(unknown)\" isn't an option.") }

signal(SIGINT) { _ in requestEnd() }
signal(SIGTERM) { _ in stopRequested = true }
atexit { restoreTerminal() }

if wantsSensors {
    probeSensors(json: jsonOut)
    exit(0)
}
if wantsSensorsStream {
    streamSensorsLive()
    exit(0)
}
if wantsImuBridge {
    runImuBridge()
    exit(0)
}

motor = openMotor()
motorPointer = Unmanaged.passUnretained(motor! as AnyObject).toOpaque()

if wantsCalibrate || wantsGyroPad || companionOpt != nil || labOpt != nil || (args.first == "signal" && args.count >= 2) {
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
    if wantsCalibrate { calibrateResonance() }
    if wantsGyroPad { runGyroPadCli() }
    if let comp = companionOpt { runCompanion(mode: comp) }
    if let lm = labOpt { runLabCli(mode: lm) }
    if args.first == "signal" && args.count >= 2 { playSignal(args[1]) }
} else if wantsSweep || wantsValkyries || wantsScifi || wantsScifiLow || wantsV8 || wantsV8Live || wantsEngineLive || !args.isEmpty {
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
    if wantsSweep { print("sweeping 100 Hz → 4 kHz…"); sweep(seconds: 5) }
    if wantsValkyries { print("trackpad: Ride of the Valkyries…"); valkyries() }
    if wantsScifi { print("trackpad: Sci-Fi Computer…"); scifi() }
    if wantsScifiLow { print("trackpad: Sci-Fi Low Crunch…"); scifiLow() }
    if wantsV8 { print("trackpad: \(engineOpt)…"); engineSynth(profileId: engineOpt, live: false, initialIdleHz: initialIdleHz) }
    if wantsV8Live || wantsEngineLive { engineSynth(profileId: engineOpt, live: true, initialIdleHz: initialIdleHz) }
    if !args.isEmpty {
        let text = args.joined(separator: " ")
        let frames = render(text)
        print("trackpad: “\(text)”")
        talk(frames, text: text)
    }
} else {
    let interactive = isatty(STDOUT_FILENO) == 1 && isatty(STDIN_FILENO) == 1
    // Too small a window: say so, and start by itself as soon as it's big enough.
    if !plain && interactive {
        var size = terminalSize()
        if size.w < 80 || size.h < 24 {
            print("\n  nospeaker needs a slightly bigger window: at least 80 × 24.")
            print("  Drag the window's corner to make it bigger, and it starts by itself.  (ctrl-c to stop)\n")
            while (size.w < 80 || size.h < 24) && !stopRequested && !jumpToCredits {
                usleep(200_000)
                size = terminalSize()
            }
            if stopRequested || jumpToCredits { exit(0) }
        }
    }
    let size = terminalSize()
    let visuals = !plain && interactive && size.w >= 80 && size.h >= 24
    show(visuals: visuals)
}
usleep(120_000)
if let motor { _ = actuatorClose?(motor) }
