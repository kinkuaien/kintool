import AppKit
import AVFoundation

@MainActor
final class AudioRecording: NSObject, AVAudioRecorderDelegate {
    enum Phase: Equatable {
        case idle, requestingPermission, recording, paused, finalizing

        var title: String {
            switch self {
            case .idle: "准备录音"
            case .requestingPermission: "等待麦克风授权"
            case .recording: "正在录音"
            case .paused: "录音已暂停"
            case .finalizing: "正在保存录音"
            }
        }

        var canStop: Bool { self == .recording || self == .paused }
    }

    private let directory = ClipboardHistory.dataDirectory.appendingPathComponent("Recordings", isDirectory: true)
    private var recorder: AVAudioRecorder?
    private(set) var phase = Phase.idle {
        didSet { if phase != oldValue { onChange?() } }
    }
    private(set) var lastSaved: URL?
    private(set) var message: String?
    var onChange: (() -> Void)?

    nonisolated static var encodingSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
    }

    static var microphoneAllowed: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

    var duration: String? {
        guard phase.canStop, let recorder else { return nil }
        let time = recorder.currentTime
        guard time.isFinite, time >= 0, time < Double(Int.max) else { return nil }
        let seconds = Int(time)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    func start() {
        guard phase == .idle else { return }
        message = nil
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: begin()
        case .notDetermined:
            phase = .requestingPermission
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] allowed in
                DispatchQueue.main.async {
                    guard let self, self.phase == .requestingPermission else { return }
                    if allowed { self.begin() } else { self.permissionDenied() }
                }
            }
        default:
            permissionDenied()
        }
    }

    private func permissionDenied() {
        message = "请在「系统设置 → 隐私与安全性 → 麦克风」允许 kintool。"
        phase = .idle
        onChange?()
    }

    private func begin() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let file = Self.outputURL(in: directory)
            let audio = try AVAudioRecorder(url: file, settings: Self.encodingSettings)
            audio.delegate = self
            guard audio.prepareToRecord(), audio.record() else {
                audio.delegate = nil
                _ = audio.deleteRecording()
                throw RecordingError.couldNotStart
            }
            recorder = audio
            phase = .recording
        } catch {
            message = "无法开始录音 · " + error.localizedDescription
            phase = .idle
            onChange?()
        }
    }

    static func outputURL(in directory: URL, at time: Date = Date(), id: UUID = UUID()) -> URL {
        let stamp = time.formatted(Date.ISO8601FormatStyle(timeZone: .current)
            .year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "-")
        return directory.appendingPathComponent("录音 \(stamp) \(id.uuidString)").appendingPathExtension("m4a")
    }

    func pauseOrResume() {
        guard let recorder else { return }
        switch phase {
        case .recording:
            recorder.pause()
            phase = .paused
        case .paused:
            if recorder.record() {
                phase = .recording
                message = nil
            } else {
                message = "无法继续录音。可以停止并保存已录内容。"
                onChange?()
            }
        default: break
        }
    }

    func stop() {
        guard let recorder, phase.canStop else { return }
        phase = .finalizing
        recorder.delegate = nil
        recorder.stop()
        finish(recorder.url, successful: true)
    }

    func finishBeforeQuitting() {
        switch phase {
        case .requestingPermission: phase = .idle
        case .recording, .paused: stop()
        default: break
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully success: Bool) {
        let file = recorder.url
        DispatchQueue.main.async { [weak self] in self?.finish(file, successful: success) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        let file = recorder.url
        DispatchQueue.main.async { [weak self] in
            guard let self, let audio = self.recorder, audio.url == file else { return }
            audio.delegate = nil
            audio.stop()
            self.finish(file, successful: false)
        }
    }

    private func finish(_ file: URL, successful: Bool) {
        guard recorder?.url == file else { return }
        recorder = nil
        let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if bytes > 0 {
            lastSaved = file
            message = successful ? "已保存 M4A 录音" : "录音中断。已保留现有文件。"
        } else {
            try? FileManager.default.removeItem(at: file)
            message = "录音没有生成可保存的文件。"
        }
        phase = .idle
    }

    func reveal() {
        if let file = lastSaved, FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                if !NSWorkspace.shared.open(directory) { message = "无法打开录音文件夹。" }
            } catch {
                message = error.localizedDescription
            }
            onChange?()
        }
    }

    enum RecordingError: LocalizedError {
        case couldNotStart
        var errorDescription: String? { "请检查默认麦克风是否可用。" }
    }
}
