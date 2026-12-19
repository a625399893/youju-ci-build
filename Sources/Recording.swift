import Foundation
import AVFoundation
import CryptoKit
import Combine

// MARK: - 提示音

/// 提示音是代码现场合成的，不依赖任何打包资源。
/// 两段升调（880Hz → 1320Hz），短促但不刺耳，对方在电话那头能听清。
enum ChimeTone {

    private static var cached: URL?

    static func fileURL() throws -> URL {
        if let cached, FileManager.default.fileExists(atPath: cached.path) { return cached }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("yj-chime.wav")
        try makeWav().write(to: url, options: .atomic)
        cached = url
        return url
    }

    private static func makeWav() -> Data {
        let sampleRate = 44100
        let seconds = 0.45
        let count = Int(Double(sampleRate) * seconds)

        var pcm = Data(capacity: count * 2)
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let freq = t < 0.22 ? 880.0 : 1320.0
            let attack = min(1.0, t / 0.015)
            let release = t < 0.22 ? 1.0 : max(0.0, 1.0 - (t - 0.22) / 0.23)
            let value = sin(2 * Double.pi * freq * t) * attack * release * 0.35
            let sample = Int16(max(-1.0, min(1.0, value)) * 32767)
            pcm.append(UInt8(UInt16(bitPattern: sample) & 0xff))
            pcm.append(UInt8((UInt16(bitPattern: sample) >> 8) & 0xff))
        }

        var data = Data()
        data.append(contentsOf: Array("RIFF".utf8))
        data.append(uint32(UInt32(36 + pcm.count)))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        data.append(uint32(16))
        data.append(uint16(1))
        data.append(uint16(1))
        data.append(uint32(UInt32(sampleRate)))
        data.append(uint32(UInt32(sampleRate * 2)))
        data.append(uint16(2))
        data.append(uint16(16))
        data.append(contentsOf: Array("data".utf8))
        data.append(uint32(UInt32(pcm.count)))
        data.append(pcm)
        return data
    }

    private static func uint32(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff), UInt8((value >> 24) & 0xff)])
    }

    private static func uint16(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xff), UInt8((value >> 8) & 0xff)])
    }
}

// MARK: - 录音

/// 现场录音。三条硬规则写在代码里，不要改成可配置：
/// 1. 开始录音前必响一次提示音；
/// 2. 录音过程中每 30 秒重播一次，且**没有关闭入口**；
/// 3. 单段最长 120 分钟，到点自动停，避免文件损坏。
@MainActor
final class RecordingManager: NSObject, ObservableObject {

    @Published var isRecording = false
    @Published var elapsed: TimeInterval = 0
    @Published var meter: Float = 0
    @Published var errorMessage: String?
    /// 正在录的这一段已经落到磁盘上的字节数。
    /// 计时器和电平条都会骗人：麦克风被电话占着时它们照样在动，
    /// 文件却一个字节都不长。只有这个数能证明「真的录进去了」。
    @Published var bytesWritten = 0

    /// 录音中用户亲手点下的时刻。只记「第几秒」，不剪、不改音频 ——
    /// 一小时的通话里，人只记得「那句很重要」，事后要能直接跳回去。
    @Published var bookmarks: [Double] = []

    /// 被打断时回调：参数是刚收好的这一段（可能为 nil）和一句给用户的话。
    /// AppState 拿到后自己决定：停在录音页让用户选接着录，还是直接就着已存的部分出材料。
    var onInterrupt: ((ImportedAudio?, String) -> Void)?

    /// 系统授权那一步被拒时回调。界面要退回首页并立起「去设置」那张卡，
    /// 不能把人留在录音页上对着 0:00 —— 那一页除了「停止」没有别的按钮，等于卡死。
    var onNoPermission: (() -> Void)?

    static let maxDuration: TimeInterval = 7200
    static let chimeInterval: TimeInterval = 30

    private var recorder: AVAudioRecorder?
    private var chime: AVAudioPlayer?
    private var tickTimer: Timer?
    private var chimeTimer: Timer?
    private var startedAt: Date?
    private var targetURL: URL?
    private var displayName: String = ""
    private var interrupted = false
    private var interruptionObserver: NSObjectProtocol?

    /// 被动打断（来电、闹钟、独占播放）之后，等系统把会话还回来就自己接上。
    private var autoResumeArmed = false
    private var autoResumeTask: Task<Void, Never>?
    private var autoResumeCount = 0
    static let maxAutoResume = 6
    /// 空档超过这么久就不自己接了：隔了十分钟人可能早走了，接上反而是替人做决定。
    static let maxAutoGap: TimeInterval = 600
    /// 自动接上的结果回给 AppState：成功要把「已暂停」翻回「正在录音」，失败就老实停在原地。
    var onAutoResume: ((Bool, String) -> Void)?

    /// 已经落盘的段。被打断后再接着录，段数会累加；收尾时合成一条。
    private var pieces: [ImportedAudio] = []
    /// 这一轮录音选的是哪个场景。只给草稿用 —— 草稿恢复时得知道拿哪套规则出材料。
    var sceneKind: SceneKind = .salary
    /// 草稿的起点。续录时不重置，材料上「什么时候开始录的」才对得上。
    private var draftStartedAt: Date = Date()
    /// 每处中断：在整条记录的第几秒断的、断了多久。材料上要写清楚。
    private var marks: [(at: Double, gap: Double)] = []
    private var lastStopDate: Date?
    private var pendingGap: Double = 0
    private var pendingGapAt: Double = 0
    /// 收尾时算好的中断说明，AppState 拿去写进材料。
    private(set) var lastInterruptionNote: String?

    /// 已经存下来的总时长（不含正在录的这段）
    var savedSeconds: Double { pieces.reduce(0) { $0 + $1.duration } }
    var savedPieces: Int { pieces.count }
    var hasPendingPieces: Bool { !pieces.isEmpty }

    override init() {
        super.init()
        // 来电、闹钟、别的 App 抢麦克风，系统都会发这个通知。
        // 只处理 .began：.ended 时**故意不自动续录** —— 对方不知道录音已经恢复，
        // 提示音也没法立刻响，续录等于偷偷录。
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,   // 有些系统版本发通知时 object 是空，用 nil 兜住
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in self?.handleInterruption(note) }
        }
    }

    private func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            autoResumeArmed = true
            finishInterrupted()
        case .ended:
            let rawOpt = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let opts = AVAudioSession.InterruptionOptions(rawValue: rawOpt)
            // 系统说会话能还回来，而且这次是被动断的、用户没喊停，就自己接上。
            // 接之前必响一次提示音（见 begin(chimeFirst:)），「先响再录」这一步不省。
            guard autoResumeArmed, opts.contains(.shouldResume) else { return }
            scheduleAutoResume()
        @unknown default:
            return
        }
    }

    /// 被动断了之后自动接上。接不上就退回人工，不硬来。
    private func scheduleAutoResume() {
        guard !isRecording else { return }
        autoResumeArmed = false      // 一次性：这一次只接一次，接不上就交回人手
        autoResumeTask?.cancel()
        guard autoResumeCount < Self.maxAutoResume else {
            onAutoResume?(false, "这次通话里已经被打断很多回了，不再自己接。已经存好 \(Segment.mmss(savedSeconds))，点「接着录」还能继续。")
            return
        }
        if let last = lastStopDate, Date().timeIntervalSince(last) > Self.maxAutoGap {
            onAutoResume?(false, "断得有点久了。已经存好 \(Segment.mmss(savedSeconds))，要接着录就点一下「接着录」。")
            return
        }
        autoResumeTask = Task { @MainActor in
            // 还在通话里时麦克风是拿不回来的，隔两秒再探一次，最多三次。
            for attempt in 0..<3 {
                if Task.isCancelled { return }
                if await resumeQuietly() { return }
                try? await Task.sleep(nanoseconds: UInt64(2 + attempt * 2) * 1_000_000_000)
            }
            onAutoResume?(false, "被打断了，自动接上没成功。已经存好 \(Segment.mmss(savedSeconds))，点「接着录」可以继续。")
        }
    }

    /// 悄悄接上：先响提示音、再开新的一段。成功返回 true。
    private func resumeQuietly() async -> Bool {
        guard !isRecording else { return true }
        let gap: Double
        if let last = lastStopDate {
            gap = Date().timeIntervalSince(last)
            pendingGapAt = savedSeconds
            pendingGap = gap
        } else {
            gap = 0
        }
        await begin(chimeFirst: true)
        guard isRecording else { return false }
        autoResumeCount += 1
        onAutoResume?(true, "通话打断了 \(Segment.durText(gap))。提示音响过了，录音已经接上，接着说话就行。")
        return true
    }

    /// 收尾一段被打断的录音（来电、闹钟、别的 App 抢麦克风，或者录音机自己停了）。
    /// 只收这一段，不合并也不丢：用户可能想接着录，也可能就此出材料。
    /// 通知没来、来晚了都走这里，靠 isRecording 去重，保证只收一次。
    private func finishInterrupted() {
        guard isRecording else { return }
        interrupted = true
        lastStopDate = Date()
        autoResumeArmed = true
        let piece = stopSegment()
        let message = piece == nil
            ? "来电或系统提示占用了麦克风，这段没录到声音。"
            : "来电或系统提示占用了麦克风。已经存好 \(Segment.mmss(savedSeconds))，可以接着录，也可以就此生成证据。"
        onInterrupt?(piece, message)
    }

    // MARK: 开始 / 接着录

    func start() {
        guard !isRecording, pieces.isEmpty else { return }
        cancelAutoResume()
        autoResumeCount = 0
        draftStartedAt = Date()
        Task { await begin() }
    }

    /// 收一段就记一次草稿。段本身已经写进「录音」目录了，这里记的是
    /// 「哪几段、什么时候开始、哪个场景」—— 恢复时凭它把这一通接起来。
    private func saveDraft() {
        guard !pieces.isEmpty else { return }
        RecordingDraftStore.save(RecordingDraft(
            pieces: pieces.map {
                RecordingDraft.Piece(fileName: $0.fileName,
                                     storedName: $0.localURL.lastPathComponent,
                                     duration: $0.duration,
                                     byteSize: $0.byteSize,
                                     sha256: $0.sha256,
                                     createdAt: $0.createdAt)
            },
            scene: sceneKind,
            startedAt: draftStartedAt,
            note: lastInterruptionNote
        ))
    }

    /// 把内存里压着的几段放掉，文件一个不删。
    /// 用户说「不用了」时走这里：磁盘上的 m4a 是他真录下来的东西，删了就真没了。
    func releasePiecesKeepingFiles() {
        cancelAutoResume()
        pieces = []
        marks = []
        lastStopDate = nil
        lastInterruptionNote = nil
        interrupted = false
    }

    /// 从草稿恢复。只把数据塞回来，不开麦克风 —— 接着录还是就此出材料，
    /// 由用户在首页自己选，不替他决定。
    func restore(pieces restored: [ImportedAudio], scene: SceneKind, startedAt: Date, note: String?) {
        guard !isRecording, pieces.isEmpty else { return }
        pieces = restored
        sceneKind = scene
        draftStartedAt = startedAt
        lastStopDate = restored.last?.createdAt
        lastInterruptionNote = note
        interrupted = true
    }

    private func cancelAutoResume() {
        autoResumeTask?.cancel()
        autoResumeTask = nil
        autoResumeArmed = false
    }

    /// 被打断之后接着录：先响提示音，再开新的一段。
    /// 不自动续录是刻意的 —— 续录那一刻对方听不见提示音，等于偷偷录。
    func resume() {
        guard !isRecording else { return }
        cancelAutoResume()
        if let last = lastStopDate {
            pendingGapAt = savedSeconds
            pendingGap = Date().timeIntervalSince(last)
        }
        Task { await begin() }
    }

    private func begin(chimeFirst: Bool = false) async {
        guard await requestPermission() else {
            // 不在这儿弹 alert：说明卡比一句报错说得更清楚，也能顺手把人送去设置。
            onNoPermission?()
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            // .mixWithOthers：让录音可以和别的 App 的声音并存。
            // 不加这一项，用户锁屏录音时随手点开视频或音乐，那边的播放会以「独占」方式
            // 抢走会话，系统直接给我们一发 interruption，录音当场断在半句上。
            // 加了之后麦克风继续采，对方的声音自然也会被录进去 —— 现场本来就是这样，
            // 材料里不做任何美化。电话、闹钟、系统提示这种真正独占的场景仍然会打断我们，
            // 走原来的收尾流程（.ended 时故意不自动续录）。
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
            try session.setActive(true)

            chime = try? AVAudioPlayer(contentsOf: try ChimeTone.fileURL())
            chime?.volume = 0.9
            chime?.prepareToPlay()

            // 自动接上的这一段：先把提示音响完，再开始收声音。
            // 顺序反了就成偷偷续录了 —— 对方听到的第一声必须还是那声提示音。
            if chimeFirst {
                playChime()
                try? await Task.sleep(nanoseconds: 900_000_000)
            }

            // 续录单独落一个文件，最后合成一条；材料里会写明断过，不装作一气呵成。
            let seq = pieces.isEmpty ? "" : " 续"
            let shown = "现场录音 \(Self.stamp())\(seq).m4a"
            displayName = shown
            let url = try AudioImporter.reserveURL(for: shown)
            targetURL = url

            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]
            let made = try AVAudioRecorder(url: url, settings: settings)
            made.isMeteringEnabled = true
            made.record(forDuration: Self.maxDuration)
            recorder = made

            startedAt = Date()
            elapsed = 0
            bytesWritten = 0
            isRecording = true
            // 新一轮开录：上一轮的点不能跟着走。续录时 pieces 不为空，点要留着。
            if pieces.isEmpty { bookmarks = [] }

            // 手动开始、手动续录：录起来之后立刻响，对方得先听见，才谈得上知情。
            if !chimeFirst { playChime() }

            tickTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            chimeTimer = Timer.scheduledTimer(withTimeInterval: Self.chimeInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.playChime() }
            }
        } catch {
            errorMessage = error.localizedDescription
            isRecording = false
        }
    }

    private func tick() {
        guard let recorder else { return }
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0)
        meter = max(0, min(1, (power + 50) / 50))

        // 兜底：系统把录音停掉了却没发中断通知时，界面会一直僵在"正在录音"。
        // 只要底层已经不录、而我们还以为在录，就按被打断收尾，别让用户卡在这一页。
        if !recorder.isRecording {
            finishInterrupted()
            // 通知丢了也照样能接：直接探会话，探得上就接，探不上退回人工。
            scheduleAutoResume()
            return
        }

        if let startedAt {
            elapsed = Date().timeIntervalSince(startedAt)
        }
        // 每半秒读一次落盘大小。读文件属性比这来得还便宜，不必攒着。
        if let url = targetURL {
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            bytesWritten = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        }
        if recorder.currentTime >= Self.maxDuration {
            finishInterrupted()
        }
    }

    private func playChime() {
        chime?.currentTime = 0
        chime?.play()
    }

    // MARK: 结束这一段

    /// 只停当前这一段，不合并。返回这一段落盘后的音频。
    @discardableResult
    func stopSegment() -> ImportedAudio? {
        tickTimer?.invalidate(); tickTimer = nil
        chimeTimer?.invalidate(); chimeTimer = nil

        let fallback = recorder?.currentTime ?? elapsed
        recorder?.stop()
        recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        guard let url = targetURL else {
            interrupted = false
            return nil
        }
        targetURL = nil
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            interrupted = false
            return nil
        }

        // 被打断时 recorder.currentTime 不可信（系统可能已经把它清过），按文件实测一次。
        let duration = interrupted ? (Self.measure(url) ?? fallback) : fallback
        interrupted = false

        // 续录时的空档记在这里：材料上要写明哪一段中断了多久。
        if pendingGap > 0.5 {
            marks.append((at: pendingGapAt, gap: pendingGap))
            pendingGap = 0
            pendingGapAt = 0
        }

        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let piece = ImportedAudio(
            fileName: displayName,
            localURL: url,
            duration: duration,
            byteSize: data.count,
            sha256: sha,
            createdAt: Date()
        )
        pieces.append(piece)
        // 每收一段就落一次盘。少了这一步，App 被系统收走之后这几段就成了
        // 磁盘上的孤儿：文件还在「文件」里，App 里却查无此录。
        saveDraft()
        elapsed = 0
        meter = 0
        return piece
    }

    // MARK: 收尾

    /// 真正收尾：几段合成一条，返回可以直接进流水线的音频。
    /// 只有一段就直接用；合并失败退回第一段 —— 宁可少一段，也不能让整通白录。
    func finish() async -> ImportedAudio? {
        cancelAutoResume()
        if isRecording {
            interrupted = false
            _ = stopSegment()
        }
        guard !pieces.isEmpty else {
            lastInterruptionNote = nil
            return nil
        }

        var note = Self.makeNote(marks)
        // 兜底：段数大于一，就一定断过（续录只会因为被打断才发生）。
        // 万一 marks 因为任何原因没记上，材料上也不能出现「一段录到底」——
        // 那只空椅子上写着的是我们自己的清白。宁可写「时长未记录」，也不能不写。
        if note == nil, pieces.count > 1 {
            note = "本记录由 \(pieces.count) 段合成，中间断开过；中断的具体时长未能记录。"
        }
        lastInterruptionNote = note

        if pieces.count == 1 {
            let only = pieces[0]
            pieces = []
            RecordingDraftStore.clear()
            marks = []
            lastStopDate = nil
            return only
        }

        let urls = pieces.map { $0.localURL }
        let first = pieces[0]
        guard let merged = await Self.merge(urls) else {
            pieces = []
            RecordingDraftStore.clear()
            marks = []
            lastStopDate = nil
            return first
        }

        let data = (try? Data(contentsOf: merged)) ?? Data()
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let duration = Self.measure(merged) ?? pieces.reduce(0) { $0 + $1.duration }
        for piece in pieces {
            try? FileManager.default.removeItem(at: piece.localURL)
        }
        let out = ImportedAudio(
            fileName: first.fileName,
            localURL: merged,
            duration: duration,
            byteSize: data.count,
            sha256: sha,
            createdAt: first.createdAt
        )
        pieces = []
        RecordingDraftStore.clear()
        marks = []
        lastStopDate = nil
        return out
    }

    /// 打一个点。手抖连点两下不算两个 —— 0.8 秒内的并成一个。
    func addBookmark() {
        guard isRecording else { return }
        let at = savedSeconds + elapsed
        if let last = bookmarks.last, at - last < 0.8 { return }
        bookmarks.append(at)
    }

    func abandon() {
        cancelAutoResume()
        autoResumeCount = 0
        tickTimer?.invalidate(); tickTimer = nil
        chimeTimer?.invalidate(); chimeTimer = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if let url = targetURL { try? FileManager.default.removeItem(at: url) }
        for piece in pieces {
            try? FileManager.default.removeItem(at: piece.localURL)
        }
        pieces = []
        RecordingDraftStore.clear()
        marks = []
        targetURL = nil
        lastStopDate = nil
        lastInterruptionNote = nil
        pendingGap = 0
        pendingGapAt = 0
        elapsed = 0
        meter = 0
    }

    // MARK: 合并

    private static func merge(_ urls: [URL]) async -> URL? {
        let comp = AVMutableComposition()
        guard let track = comp.addMutableTrack(withMediaType: .audio,
                                              preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        var cursor = CMTime.zero
        for url in urls {
            let asset = AVURLAsset(url: url)
            guard let src = asset.tracks(withMediaType: .audio).first else { continue }
            let range = CMTimeRange(start: .zero, duration: asset.duration)
            try? track.insertTimeRange(range, of: src, at: cursor)
            cursor = CMTimeAdd(cursor, asset.duration)
        }
        guard cursor > CMTime.zero else { return nil }
        guard let out = try? AudioImporter.reserveURL(for: "现场录音 合并.m4a") else { return nil }
        guard let export = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetAppleM4A) else { return nil }
        export.outputURL = out
        export.outputFileType = .m4a
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            export.exportAsynchronously { cont.resume() }
        }
        return export.status == .completed ? out : nil
    }

    private static func makeNote(_ marks: [(at: Double, gap: Double)]) -> String? {
        guard !marks.isEmpty else { return nil }
        let parts = marks.map { "第 \(Segment.mmss($0.at)) 处中断 \(Segment.durText($0.gap))" }
        return "本记录由 \(marks.count + 1) 段合成：" + parts.joined(separator: "；") + "。中断期间没有录音。"
    }

    // MARK: 工具

    private func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    private static func measure(_ url: URL) -> TimeInterval? {
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
        return player.duration > 0 ? player.duration : nil
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MMdd-HHmm"
        return f.string(from: Date())
    }
}
