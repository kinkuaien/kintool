import AppKit
import AVFoundation
@preconcurrency import ScreenCaptureKit

enum VideoPhase: Equatable {
    case unavailable, idle, selecting, selectingRegion, starting, recording, saving

    var title: String {
        switch self {
        case .unavailable: "录屏需要 macOS 15 或更高版本"
        case .idle: "准备录屏"
        case .selecting: "等待选择屏幕或窗口"
        case .selectingRegion: "等待框选录屏区域"
        case .starting: "正在启动录屏"
        case .recording: "正在录屏"
        case .saving: "正在保存视频"
        }
    }

    var isSelecting: Bool { self == .selecting || self == .selectingRegion }

    var hasSession: Bool { self == .starting || self == .recording || self == .saving }
}

@available(macOS 15.0, *)
@MainActor
final class ScreenRecording: NSObject, SCContentSharingPickerObserver, SCStreamDelegate, SCRecordingOutputDelegate {
    private var stream: SCStream?
    private var regionPreparation: Task<Void, Never>?
    private var output: SCRecordingOutput?
    private var file: URL?
    private var systemAudio = false
    private var finishingTimer: Timer?
    private var streamError: Error?
    private var streamStopped = false
    private(set) var lastFile: URL?
    private(set) var message: String?
    private(set) var phase = VideoPhase.idle
    var onChange: (() -> Void)?

    func start(systemAudio: Bool) {
        guard phase == .idle else { return }
        self.systemAudio = systemAudio
        message = nil
        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleDisplay, .singleWindow]
        configuration.allowsChangingSelectedContent = false
        picker.defaultConfiguration = configuration
        picker.maximumStreamCount = 1
        picker.add(self)
        picker.isActive = true
        setPhase(.selecting)
        picker.present()
    }

    func start(region: CaptureRegion, systemAudio: Bool) {
        guard phase == .idle else { return }
        self.systemAudio = systemAudio
        message = nil
        setPhase(.starting)
        regionPreparation = Task { [weak self] in
            guard let self else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard !Task.isCancelled else { return }
                self.regionPreparation = nil
                guard let selection = region.connectedDisplay,
                      let display = content.displays.first(where: { $0.displayID == selection.id }),
                      let config = Self.regionConfiguration(region.rect, displaySize: region.displaySize)
                else { throw Failure.regionUnavailable }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                self.begin(filter, region: config)
            } catch {
                guard !Task.isCancelled else { return }
                self.regionPreparation = nil
                self.finish(error: error)
            }
        }
    }

    nonisolated static func regionConfiguration(_ rect: CGRect, displaySize: CGSize) -> CGRect? {
        guard CGRect(origin: .zero, size: displaySize).contains(rect), rect.width >= 8, rect.height >= 8 else { return nil }
        return rect
    }

    func stop() {
        if phase == .selecting {
            closePicker()
            setPhase(.idle)
            return
        }
        if let regionPreparation {
            regionPreparation.cancel()
            self.regionPreparation = nil
            setPhase(.idle)
            return
        }
        guard (phase == .starting || phase == .recording), let stream else { return }
        setPhase(.saving)
        waitForFinalization()
        let streamID = ObjectIdentifier(stream)
        stream.stopCapture { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.stream.map(ObjectIdentifier.init) == streamID else { return }
                self.streamStopped = true
                if let error { self.finish(error: error) }
            }
        }
    }

    func reveal() {
        if let lastFile, FileManager.default.fileExists(atPath: lastFile.path) {
            NSWorkspace.shared.activateFileViewerSelecting([lastFile])
            return
        }
        do {
            let directory = try MediaDestination.video.directory()
            if !NSWorkspace.shared.open(directory) { throw Failure.openFolder }
        } catch {
            message = error.localizedDescription
            onChange?()
        }
    }

    private func setPhase(_ phase: VideoPhase) {
        self.phase = phase
        onChange?()
    }

    var recordedDuration: String? {
        guard phase == .recording, let seconds = output?.recordedDuration.seconds,
              seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return nil }
        let time = Int(seconds)
        return String(format: "%d:%02d", time / 60, time % 60)
    }

    private func closePicker() {
        let picker = SCContentSharingPicker.shared
        picker.remove(self)
        picker.isActive = false
    }

    private func begin(_ filter: SCContentFilter, region: CGRect? = nil) {
        guard region == nil ? phase == .selecting : phase == .starting else { return }
        if phase == .selecting { setPhase(.starting) }
        do {
            let directory = try MediaDestination.video.directory()
            let date = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current)
                .year().month().day().time(includingFractionalSeconds: false))
                .replacingOccurrences(of: ":", with: "-")
            let file = directory.appendingPathComponent("录屏 \(date) \(UUID().uuidString).mp4")
            let config = SCStreamConfiguration()
            if let region { config.sourceRect = region }
            if let dimensions = Self.dimensions(rect: region ?? filter.contentRect, scale: Double(filter.pointPixelScale)) {
                config.width = dimensions.width
                config.height = dimensions.height
            }
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(VideoPreferences.frameRate))
            config.showsCursor = VideoPreferences.showsCursor
            config.capturesAudio = systemAudio
            config.excludesCurrentProcessAudio = true
            config.captureMicrophone = false
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            let destination = SCRecordingOutputConfiguration()
            destination.outputURL = file
            destination.outputFileType = .mp4
            destination.videoCodecType = .h264
            let output = SCRecordingOutput(configuration: destination, delegate: self)
            self.stream = stream
            self.output = output
            self.file = file
            self.streamStopped = false
            self.streamError = nil
            try stream.addRecordingOutput(output)
            waitForFinalization()
            let streamID = ObjectIdentifier(stream)
            stream.startCapture { [weak self] error in
                guard let error else { return }
                DispatchQueue.main.async {
                    guard let self, self.stream.map(ObjectIdentifier.init) == streamID else { return }
                    self.finish(error: error)
                }
            }
        } catch {
            finish(error: error)
        }
    }

    nonisolated static func dimensions(rect: CGRect, scale: Double) -> (width: Int, height: Int)? {
        let width = Double(rect.width) * scale
        let height = Double(rect.height) * scale
        guard width.isFinite, height.isFinite, width >= 2, height >= 2 else { return nil }
        let ratio = min(1, 3_840 / max(width, height))
        return (max(2, Int(width * ratio) / 2 * 2), max(2, Int(height * ratio) / 2 * 2))
    }

    private func waitForFinalization() {
        finishingTimer?.invalidate()
        let timer = Timer(timeInterval: 20, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.finish(error: self.phase == .starting ? Failure.startTimedOut : Failure.timedOut)
            }
        }
        finishingTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func finish(error: Error?) {
        finishingTimer?.invalidate()
        finishingTimer = nil
        if !streamStopped { stream?.stopCapture { _ in } }
        stream = nil
        output = nil
        closePicker()

        if let file {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if size > 0 {
                lastFile = file
                message = error.map { "录屏中断，已保留视频文件 · " + $0.localizedDescription } ?? "已保存 MP4 视频"
            } else {
                try? FileManager.default.removeItem(at: file)
                message = error?.localizedDescription ?? "没有生成可保存的视频。"
            }
        } else {
            message = error?.localizedDescription
        }
        file = nil
        streamError = nil
        setPhase(.idle)
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        guard stream == nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.phase == .selecting else { return }
            self.stop()
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter,
                                          for stream: SCStream?) {
        guard stream == nil else { return }
        DispatchQueue.main.async { [weak self] in
            self?.begin(filter)
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.phase == .selecting else { return }
            self.finish(error: error)
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let streamID = ObjectIdentifier(stream)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream.map(ObjectIdentifier.init) == streamID else { return }
            self.streamStopped = true
            self.streamError = error
            self.setPhase(.saving)
            self.waitForFinalization()
        }
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        let outputID = ObjectIdentifier(recordingOutput)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.output.map(ObjectIdentifier.init) == outputID, self.phase == .starting else { return }
            self.finishingTimer?.invalidate()
            self.finishingTimer = nil
            self.setPhase(.recording)
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        let outputID = ObjectIdentifier(recordingOutput)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.output.map(ObjectIdentifier.init) == outputID else { return }
            self.finish(error: error)
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        let outputID = ObjectIdentifier(recordingOutput)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.output.map(ObjectIdentifier.init) == outputID else { return }
            self.finish(error: self.streamError)
        }
    }

    private enum Failure: LocalizedError {
        case openFolder, timedOut, startTimedOut, regionUnavailable

        var errorDescription: String? {
            switch self {
            case .openFolder: "无法打开录屏文件夹。"
            case .regionUnavailable: "录屏选区不可用。请检查显示器连接后重新选区。"
            case .startTimedOut: "macOS 未能在 20 秒内启动录屏。"
            case .timedOut: "macOS 尚未报告录屏已保存，视频可能无法播放。"
            }
        }
    }
}
