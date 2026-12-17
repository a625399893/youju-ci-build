import AVFoundation
import Foundation
import Speech
import WhisperKit

/// 本机识别的三档引擎。都在这台手机里算，任何一档都不把音频送出去。
///
/// 为什么是三档而不是一个：
/// - `SpeechAnalyzer` 只有 iOS 26 起才有，系统自带模型，不用下载，长音频和远场最准；
/// - `WhisperKit` 从 iOS 16 起就能跑，模型要下一次（约 145MB），够不到 iOS 26 的机器靠它；
/// - `SFSpeechRecognizer` 是最老那套，切片拼出来的，做最后兜底 —— 不删，删了老系统就彻底没路。
///
/// 选谁由设备能力决定，不让用户去选：他关心的是「录音会不会出去」，不是引擎名字。
enum LocalEngineKind: String {
    /// iOS 26 的系统语音模型。零下载，长音频最稳。
    case analyzer
    /// 内置 Whisper（模型已下载）。
    case whisper
    /// 老的 SFSpeechRecognizer。
    case legacy

    /// 设置页给人看的一句话。
    var title: String {
        switch self {
        case .analyzer: return "系统模型（iOS 26）"
        case .whisper:  return "内置 Whisper"
        case .legacy:   return "系统识别（旧版）"
        }
    }

    /// 印进材料里的来源。必须带「本机」两个字 ——
    /// 材料页靠这俩字判断「音频没出过这台手机」，改文案不能把它弄丢。
    var engineName: String {
        switch self {
        case .analyzer: return "本机识别 · 系统模型"
        case .whisper:  return "本机识别 · Whisper"
        case .legacy:   return "本机识别"
        }
    }

    /// 进度条按录音时长的多少倍估。系统模型比老的切片识别快得多，Whisper 居中。
    var waitFactor: Double {
        switch self {
        case .analyzer: return 0.3
        case .whisper:  return 0.6
        case .legacy:   return 0.45
        }
    }
}

/// 本机识别统一入口。上层只认这里，不直接碰任何一个引擎。
enum LocalSpeech {

    /// 这台手机现在实际会用哪一档。都不能用就是 nil。
    static var kind: LocalEngineKind? {
        if #available(iOS 26.0, *) {
            if AnalyzerTranscriber.isUsable { return .analyzer }
        }
        if WhisperModel.isReady { return .whisper }
        if OnDeviceTranscriber.isUsable { return .legacy }
        return nil
    }

    static var isUsable: Bool { kind != nil }

    /// 为什么一档都用不了。要分开说，不然用户不知道该去开权限还是去下模型。
    static var unavailableReason: String {
        if SFSpeechRecognizer.authorizationStatus() != .authorized {
            return "语音识别权限没开。去「设置 → 有据」打开，再来一次。"
        }
        if #available(iOS 26.0, *) {
            return "系统还没有中文语音模型，内置 Whisper 也没下载。去设置页下一下模型，或者接上电脑上的转写服务。"
        }
        return "这台手机的系统识别不支持离线中文，内置模型也没下载。去设置页下一下模型，或者接上电脑上的转写服务。"
    }

    static func make() -> Transcribing? {
        switch kind {
        case .analyzer:
            if #available(iOS 26.0, *) { return AnalyzerTranscriber() }
            return nil
        case .whisper:
            return WhisperTranscriber()
        case .legacy:
            return OnDeviceTranscriber()
        case .none:
            return nil
        }
    }

    /// 语音识别授权和麦克风是两套。系统模型和老的识别器共用这一个权限。
    static func requestAuthorization() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }
}

// MARK: - 内置模型

/// 内置 Whisper 模型的下载与落盘。
///
/// 不把模型打进 ipa：base 就 145MB，装进 1.3MB 的包里等于让所有人陪跑。
/// 谁需要谁下，iOS 26 的用户根本碰不到这一步。
enum WhisperModel {

    /// base 是多语言版里最省的一档，中文够用；tiny 太小，专有名词和数字会错得离谱。
    static let variant = "base"
    static let sizeText = "145MB"

    private static let pathKey = "yj.whisperModelPath"

    /// 下载根目录。放 Application Support：不进 iCloud 备份清单，
    /// 也不像 Documents 那样暴露在「文件」App 里被误删。
    static var baseDirectory: URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WhisperModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// 模型目录。取回后要再验一次存在 —— 用户可能重装或清理过存储，
    /// 光信 UserDefaults 里那条路径会在转写那一刻才炸。
    static var folder: URL? {
        guard let saved = UserDefaults.standard.string(forKey: pathKey), !saved.isEmpty else { return nil }
        let url = URL(fileURLWithPath: saved)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        return url
    }

    static var isReady: Bool { folder != nil }

    /// 下载。progress 在后台线程回来，调用方自己切主线程。
    static func download(progress: @escaping (Double) -> Void) async throws -> URL {
        let folder = try await WhisperKit.download(
            variant: variant,
            downloadBase: baseDirectory,
            progressCallback: { p in progress(p.fractionCompleted) }
        )
        UserDefaults.standard.set(folder.path, forKey: pathKey)
        return folder
    }

    /// 删掉已下的模型，回到「没下载」状态。
    static func remove() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        UserDefaults.standard.removeObject(forKey: pathKey)
    }
}

/// 模型只管加载一次。每段录音都重新 load 一遍，光冷启动就是十几秒。
actor WhisperHolder {
    static let shared = WhisperHolder()

    private var pipe: WhisperKit?

    func pipeline() async throws -> WhisperKit {
        if let pipe { return pipe }
        guard let folder = WhisperModel.folder else {
            throw BackendError.server("内置模型还没下载。去设置页「音频不出手机」里下一下，大约 \(WhisperModel.sizeText)。")
        }
        let config = WhisperKitConfig(
            model: WhisperModel.variant,
            modelFolder: folder.path,
            verbose: false,
            logLevel: .error,
            prewarm: true,
            load: true,
            download: false
        )
        let made = try await WhisperKit(config)
        pipe = made
        return made
    }

    /// 换模型或删模型之后要让它重新读盘。
    func reset() {
        pipe = nil
    }
}

/// 内置 Whisper 通道。整段音频一次进去，不切片 ——
/// Whisper 自己按静音切，比我们按秒硬切干净。
struct WhisperTranscriber: Transcribing {

    var waitFactor: Double { LocalEngineKind.whisper.waitFactor }

    func transcribe(fileName: String, storedName: String, scene: SceneKind, audioDuration: Double) async throws -> TranscriptResult {
        guard let audio = AudioImporter.fileURL(for: storedName) else { throw BackendError.noAudio }

        // 和老的识别器同一条判断：这里报「没识别出人声」会让用户以为模型不行，
        // 实际是麦克风没进到音。先量峰值。
        if let db = OnDeviceTranscriber.peakDecibels(audio), db < -45 {
            throw BackendError.server("这段录音几乎没有声音（峰值 \(Int(db)) dB）。麦克风可能没进到音，或者录的时候一直静音。先点「播放这段录音」听一下。")
        }

        let pipe = try await WhisperHolder.shared.pipeline()
        let results: [TranscriptionResult]
        do {
            results = try await pipe.transcribe(
                audioPath: audio.path,
                decodeOptions: DecodingOptions(
                    language: "zh",
                    detectLanguage: false,
                    skipSpecialTokens: true
                )
            )
        } catch {
            throw BackendError.server("内置模型转写失败：\(error.localizedDescription)。录音还在，重试一次，或者把识别方式改成服务器。")
        }

        var segments: [Segment] = []
        for result in results {
            for piece in result.segments {
                let text = piece.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let start = max(0, Double(piece.start))
                let end = max(start, Double(piece.end))
                segments.append(Segment(
                    start: (start * 100).rounded() / 100,
                    end: (end * 100).rounded() / 100,
                    speaker: "1",
                    text: text
                ))
            }
        }

        guard !segments.isEmpty else {
            throw BackendError.server("这段录音没识别出人声。确认不是静音，对方说话音量够大。")
        }

        return TranscriptResult(
            segments: segments,
            duration: max(audioDuration, segments.last?.end ?? audioDuration),
            engine: LocalEngineKind.whisper.engineName
        )
    }
}

// MARK: - 系统模型（iOS 26）

/// iOS 26 起的新语音 API。系统自带模型，长音频、远场都按整段处理，不用切片。
@available(iOS 26.0, *)
struct AnalyzerTranscriber: Transcribing {

    var waitFactor: Double { LocalEngineKind.analyzer.waitFactor }

    /// 只问「系统认不认中文」。语言包是否已下载不在这里判 ——
    /// 那个要联网下，判成 false 会让一台好手机一直算「不能用」。
    static var isUsable: Bool {
        SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-CN")) != nil
    }

    func transcribe(fileName: String, storedName: String, scene: SceneKind, audioDuration: Double) async throws -> TranscriptResult {
        guard let audio = AudioImporter.fileURL(for: storedName) else { throw BackendError.noAudio }
        guard let locale = SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-CN")) else {
            throw BackendError.server("这台设备的系统识别还没有中文模型。改成内置 Whisper 或服务器再跑一次。")
        }

        if let db = OnDeviceTranscriber.peakDecibels(audio), db < -45 {
            throw BackendError.server("这段录音几乎没有声音（峰值 \(Int(db)) dB）。麦克风可能没进到音，或者录的时候一直静音。先点「播放这段录音」听一下。")
        }

        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)

        // 第一次用中文时语言包不在机器上，这里会下一趟。下过之后就是 nil，直接跳过。
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await installation.downloadAndInstall()
        }

        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (input, builder) = AsyncStream.makeStream(of: AnalyzerInput.self)

        // 结果流和喂音频必须同时跑：先喂完再收，长录音会把整段缓存在内存里。
        let collector = Task { () throws -> [Segment] in
            var out: [Segment] = []
            for try await result in transcriber.results {
                guard result.isFinal else { continue }
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let start = max(0, result.range.start.seconds)
                var end = result.range.end.seconds
                if !end.isFinite || end <= start {
                    // 极少数结果只带起点。按字数估一个尾巴，至少不出现零长区间。
                    end = start + Double(text.count) * 0.18
                }
                out.append(Segment(
                    start: (start * 100).rounded() / 100,
                    end: (end * 100).rounded() / 100,
                    speaker: "1",
                    text: text
                ))
            }
            return out
        }

        let feeding = Task {
            let file = try AVAudioFile(forReading: audio)
            let converter = AnalyzerInputConverter(analyzerFormat: format)
            let chunk: AVAudioFrameCount = 16384
            while file.framePosition < file.length {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { break }
                try file.read(into: buffer)
                if buffer.frameLength == 0 { break }
                for item in try converter.convert(buffer, at: nil) { builder.yield(item) }
            }
            for item in try converter.flush() { builder.yield(item) }
            builder.finish()
        }

        _ = try await feeding.value
        let last = try await analyzer.analyzeSequence(input)
        if let last {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }

        let segments = try await collector.value
        guard !segments.isEmpty else {
            throw BackendError.server("这段录音没识别出人声。确认不是静音，对方说话音量够大。")
        }

        return TranscriptResult(
            segments: segments,
            duration: max(audioDuration, segments.last?.end ?? audioDuration),
            engine: LocalEngineKind.analyzer.engineName
        )
    }
}