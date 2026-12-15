import AVFoundation
import Foundation
import Speech

/// 手机自己识别：音频不出这台设备。
///
/// 只有电脑上的转写服务连不上时才走这条 —— 那边有说话人分离，也能扛一小时的长通话；
/// 这里是兜底，保的是「服务没开，你也不至于把录音传进别人的服务器」。
///
/// 系统识别器单次请求有硬上限（端上约两分钟），所以长录音必须切片：
/// 每片 50 秒、片间留 2 秒重叠，只取重叠区之前的内容来去重。
/// 不靠比对文字去重 —— 中文标点一改，字面比对就失效了。
final class OnDeviceTranscriber: Transcribing {

    /// 端上比电脑上的离线模型快得多，进度条要按这个节奏走。
    var waitFactor: Double { 0.45 }

    private let chunkSeconds = 50.0
    private let overlapSeconds = 2.0

    /// 能不能用：拿到语音识别授权 + 语言支持 + 真的能离线跑。
    ///
    /// `supportsOnDeviceRecognition` 为假时必须放弃。这时候硬用系统识别器，
    /// 音频会走 Apple 的服务器 —— 和「不出手机」正好相反，比不能用更糟。
    static var isUsable: Bool {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return false }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) else { return false }
        return recognizer.supportsOnDeviceRecognition
    }

    /// 这台手机为什么不能自己识别。给「识别方式」和报错用 ——
    /// 只写「不支持」的话，用户不知道该去开哪个开关。
    static var unavailableReason: String {
        if SFSpeechRecognizer.authorizationStatus() != .authorized {
            return "语音识别权限没开。去「设置 → 有据」打开，再来一次。"
        }
        return "这台手机的语音识别不支持离线中文。录音已经存好了，改成走服务器再跑一次。"
    }

    /// 语音识别的授权和麦克风是两套。只给麦克风、不给这个，端上识别一律起不来。
    static func requestAuthorization() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    func transcribe(fileName: String, storedName: String, scene: SceneKind, audioDuration: Double) async throws -> TranscriptResult {
        guard let audio = AudioImporter.fileURL(for: storedName) else { throw BackendError.noAudio }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              recognizer.supportsOnDeviceRecognition else {
            throw BackendError.server("这台手机没法做离线中文识别。录音已经存好了，连上电脑上的转写服务再跑一次。")
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw BackendError.server("语音识别权限没开。去「设置 → 有据」把它打开，再来一次。")
        }

        let total = max(audioDuration, 1.0)

        // 「No speech detected」有两种完全不同的原因，用户分不出来：
        // 人没说话（他知道），和麦克风根本没进到音（他看不出来，播出来只是一段安静）。
        // 先量一下峰值，把后者单独报出来，别让它伪装成识别失败。
        if let db = Self.peakDecibels(audio), db < -45 {
            throw BackendError.server("这段录音几乎没有声音（峰值 \(Int(db)) dB）。麦克风可能没进到音，或者录的时候一直静音。先点「播放这段录音」听一下。")
        }

        // 短录音不切片。32 秒的东西切一刀只是多一次导出，
        // 而导出这一步本身就可能把音频弄坏 —— 「No speech detected」有时是切片弄出来的假象。
        if total <= chunkSeconds {
            let pieces = try await recognize(audio, using: recognizer, index: 0)
            let short = Self.merge(pieces, keepUntil: total, offset: 0)
            guard !short.isEmpty else {
                throw BackendError.server("这段录音没识别出人声。确认不是静音，对方说话音量够大。")
            }
            return TranscriptResult(
                segments: short,
                duration: max(total, short.last?.end ?? total),
                engine: "本机识别"
            )
        }
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("yj-od-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        var out: [Segment] = []
        var offset = 0.0
        var index = 0

        while offset < total {
            let length = min(chunkSeconds + overlapSeconds, total - offset)
            // 最后一片不再截尾，前面每片都丢掉重叠那一段，避免同一句话出现两次。
            let keepUntil = offset + length >= total ? length : length - overlapSeconds
            let sliceURL = work.appendingPathComponent("\(index).m4a")
            try await export(audio, from: offset, length: length, to: sliceURL, index: index)
            let pieces = try await recognize(sliceURL, using: recognizer, index: index)
            out.append(contentsOf: Self.merge(pieces, keepUntil: keepUntil, offset: offset))
            offset += length
            index += 1
        }

        guard !out.isEmpty else {
            throw BackendError.server("这段录音没识别出人声。确认不是静音，对方说话音量够大。")
        }
        return TranscriptResult(
            segments: out,
            duration: max(total, out.last?.end ?? total),
            engine: "本机识别"
        )
    }

    /// 前十几秒的峰值电平，单位 dBFS。近距离说话通常 -30 到 -10；
    /// -45 以下基本可以判断「没进到音」，而不是「识别器不懂」。
    static func peakDecibels(_ url: URL, sampleSeconds: Double = 12) -> Double? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let frames = AVAudioFrameCount(min(Double(file.length), format.sampleRate * sampleSeconds))
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        guard (try? file.read(into: buffer)) != nil, let data = buffer.floatChannelData else { return nil }
        var peak: Float = 0
        for ch in 0..<Int(format.channelCount) {
            let channel = data[ch]
            for i in 0..<Int(buffer.frameLength) {
                peak = max(peak, abs(channel[i]))
            }
        }
        guard peak > 0 else { return -160 }
        return Double(20 * log10(peak))
    }

    // MARK: - 切片

    private func export(_ source: URL, from start: Double, length: Double, to dest: URL, index: Int) async throws {
        let asset = AVURLAsset(url: source)
        let range = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            duration: CMTime(seconds: length, preferredTimescale: 600)
        )

        // 先用直通：m4a 切 m4a 不必重新编码，一小时的录音也不会卡在切片上。
        // 格式对不上（比如源文件是 wav）再退回 AppleM4A 重编。
        let presets = [AVAssetExportPresetPassthrough, AVAssetExportPresetAppleM4A]
        var lastError: Error?
        for preset in presets {
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            try? FileManager.default.removeItem(at: dest)
            session.outputURL = dest
            session.outputFileType = .m4a
            session.timeRange = range
            do {
                try await run(session)
                return
            } catch {
                lastError = error
            }
        }
        let why = lastError?.localizedDescription ?? "两种预设都试过，都建不出会话"
        throw BackendError.server("切第 \(index + 1) 片没成功（起点 \(Int(start)) 秒）：\(why)")
    }

    private func run(_ session: AVAssetExportSession) async throws {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously {
                continuation.resume()
            }
        }
        if session.status != .completed {
            throw session.error ?? BackendError.server("切片导出没完成。")
        }
    }

    // MARK: - 识别

    private func recognize(_ url: URL, using recognizer: SFSpeechRecognizer, index: Int) async throws -> [RawPiece] {
        let request = SFSpeechURLRecognitionRequest(url: url)
        // 这一行是「音频不出手机」的全部依据。少了它，音频就进了 Apple 的服务器。
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        if #available(iOS 16.0, *) { request.addsPunctuation = true }
        request.taskHint = .dictation

        // 回调会在识别线程上来，可能先给一次错误再给一次结果。
        // 同一个 continuation 被 resume 两次，进程直接崩在
        // SWIFT TASK CONTINUATION MISMATCH 上 —— 用个小盒子把它锁住。
        let once = OneShot()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[RawPiece], Error>) in
            recognizer.recognitionTask(with: request) { result, error in
                guard once.claim() else { return }
                if let error {
                    continuation.resume(throwing: BackendError.server("识别第 \(index + 1) 片时出错：\(error.localizedDescription)"))
                    return
                }
                // 端上识别最后一定会给一次 isFinal 的结果；中途的 partial 不要，
                // 否则同一片会被写成好几遍。
                guard let result, result.isFinal else {
                    once.release()
                    return
                }
                let pieces = result.bestTranscription.segments.map {
                    RawPiece(start: $0.timestamp, end: $0.timestamp + $0.duration, text: $0.substring)
                }
                continuation.resume(returning: pieces)
            }
        }
    }

    // MARK: - 合并成一句一条

    struct RawPiece {
        let start: Double
        let end: Double
        let text: String
    }

    /// 词级结果拼成句级。断句只看两件事：停顿超过 0.8 秒，或者上一句已经以句末标点收尾。
    /// 中文识别返回的是词元，不拼起来逐字稿会变成一行一个字。
    static func merge(_ pieces: [RawPiece], keepUntil: Double, offset: Double) -> [Segment] {
        var out: [Segment] = []
        var buffer = ""
        var start = 0.0
        var last = 0.0

        func flush() {
            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            out.append(Segment(
                start: (offset + start).rounded(to: 2),
                end: (offset + last).rounded(to: 2),
                speaker: "1",
                text: text
            ))
            buffer = ""
        }

        for piece in pieces where piece.start < keepUntil {
            let text = piece.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if buffer.isEmpty {
                start = piece.start
            } else if piece.start - last > 0.8 || (buffer.last.map { "。！？".contains($0) } ?? false) {
                flush()
                start = piece.start
            }
            // 中文词元之间不加空格；带标点的粘贴直接串上。
            buffer += text
            last = piece.end
        }
        flush()
        return out
    }
}

/// 只放一次行。识别回调是异步的，续体只能被 resume 一次。
final class OneShot {
    private var locked = false
    private let guardLock = NSLock()

    /// 拿到放行权返回 true；已经有人拿过就返回 false。
    func claim() -> Bool {
        guardLock.lock()
        defer { guardLock.unlock() }
        if locked { return false }
        locked = true
        return true
    }

    /// 这次回调不打算结束，把放行权还回去，等下一次结果。
    func release() {
        guardLock.lock()
        locked = false
        guardLock.unlock()
    }
}

private extension Double {
    func rounded(to digits: Int) -> Double {
        let factor = pow(10.0, Double(digits))
        return (self * factor).rounded() / factor
    }
}
