import AVFoundation
import AviaCallsCore
import CoreAudio
import os

/// Забирает звук, который проигрывает Zoom, через Core Audio process tap (macOS 14.4+).
final class ZoomTap {
    private let writer: TrackWriter
    private let queue = DispatchQueue(label: "aviacalls.zoomtap")      // управление: открыть, закрыть, слушатель устройств
    private let ioQueue = DispatchQueue(label: "aviacalls.zoomtap.io") // звук; на очереди управления нельзя: AudioDeviceStop ждёт, пока
                                                                       // отработает колбэк, и с одной очередью это взаимная блокировка
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var running = false
    private var listener: AudioObjectPropertyListenerBlock?
    private var outputAddress = address(kAudioHardwarePropertyDefaultOutputDevice)

    init(writer: TrackWriter) { self.writer = writer }

    func start() {
        queue.sync {
            running = true
            // сменили устройство вывода (подключили наушники) — агрегат привязан к старому, пересобираем.
            // Это мимо CaptureGate: tap встаёт, не дожидаясь звука Zoom, — пишем в лог, чтобы было видно при разборе
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                RecorderController.log.notice("сменилось устройство вывода: пересоздаю tap Zoom")
                self?.reopen()
            }
            listener = block
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &outputAddress, queue, block)
            reopen()
        }
    }

    func stop() {
        queue.sync {
            running = false
            if let listener { AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &outputAddress, queue, listener) }
            listener = nil
            close()
        }
    }

    private func reopen() {
        guard running else { return }
        close()
        do { try open() } catch {
            NSLog("ZoomTap: open failed: %@", "\(error)")
            // Zoom ещё не подключил звук или нет разрешения — пробуем снова; тишину TrackWriter добьёт сам
            close()
            queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.deviceID == kAudioObjectUnknown else { return }
                self.reopen()
            }
        }
    }

    private func open() throws {
        let processes = try Self.zoomProcesses()
        guard !processes.isEmpty else { throw TapError("Zoom не найден среди аудиопроцессов") }

        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.muteBehavior = .unmuted
        description.isPrivate = true
        try check(AudioHardwareCreateProcessTap(description, &tapID), "создать tap")

        var asbd = AudioStreamBasicDescription()
        try read(tapID, kAudioTapPropertyFormat, &asbd)
        guard let format = AVAudioFormat(streamDescription: &asbd) else { throw TapError("непонятный формат tap") }

        // Агрегат только из tap, без устройства вывода: с устройством вывода внутри он замолкает,
        // как только микрофон включает эхоподавление (проверено на Zoom 7.0.6, macOS 26.5).
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AviaCalls",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID), "создать агрегатное устройство")

        let writer = self.writer
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, ioQueue) { _, input, _, _, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else { return }
            writer.append(buffer)
        }, "создать IOProc")
        try check(AudioDeviceStart(deviceID, procID), "запустить устройство")
    }

    private func close() {
        if deviceID != kAudioObjectUnknown {
            AudioDeviceStop(deviceID, procID)
            if let procID { AudioDeviceDestroyIOProcID(deviceID, procID) }
            AudioHardwareDestroyAggregateDevice(deviceID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        deviceID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        procID = nil
    }

    /// Все аудиопроцессы Zoom: звук может играть не главный процесс, а помощник.
    static func zoomProcesses() throws -> [AudioObjectID] {
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        try check(AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size), "список аудиопроцессов")
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        try check(AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids), "список аудиопроцессов")
        return ids.filter { id in
            var bundle = "" as CFString
            return (try? read(id, kAudioProcessPropertyBundleID, &bundle)) != nil && (bundle as String).hasPrefix("us.zoom")
        }
    }
}

/// Идёт ли у Zoom свой звук: ввод и вывод его аудиопроцессов. По этому AudioCapture решает, когда открыть захват
/// (см. CaptureGate). Читаем опросом: слушатель на IsRunningInput/Output не срабатывает (macOS 26.6, проверено
/// 15.12.2026; так же в developer.apple.com/forums/thread/770348). Трогаем только из фоновой очереди опроса Zoom.
final class ZoomAudioWatcher {
    private var bundles: [AudioObjectID: String] = [:]   // bundle ID объекта процесса не меняется: читаем раз на объект

    /// nil — CoreAudio не ответил, состояние неизвестно: гейт тогда остаётся как был, а не закрывает микрофон зря.
    func state() -> CaptureGate.Zoom? {
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return nil }
        let alive = Set(ids)
        bundles = bundles.filter { alive.contains($0.key) }
        var zoom = CaptureGate.Zoom(input: false, output: false)
        for id in ids where bundle(id)?.hasPrefix("us.zoom") == true {
            var input: UInt32 = 0, output: UInt32 = 0
            guard (try? read(id, kAudioProcessPropertyIsRunningInput, &input)) != nil,
                  (try? read(id, kAudioProcessPropertyIsRunningOutput, &output)) != nil else { return nil }
            if input != 0 { zoom.input = true }
            if output != 0 { zoom.output = true }
        }
        return zoom
    }

    private func bundle(_ id: AudioObjectID) -> String? {
        if let known = bundles[id] { return known }
        var value = "" as CFString
        guard (try? read(id, kAudioProcessPropertyBundleID, &value)) != nil else { return nil }   // не вышло — спросим в следующий раз
        bundles[id] = value as String
        return value as String
    }
}

struct TapError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

private func check(_ status: OSStatus, _ what: String) throws {
    if status != noErr { throw TapError("не удалось \(what): OSStatus \(status)") }
}

private func read<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) throws {
    var addr = address(selector)
    var size = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0) }
    try check(status, "прочитать свойство \(selector)")
}
