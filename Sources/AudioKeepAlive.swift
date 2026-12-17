import Foundation
import AVFoundation

/// 静音音频保活：让 App 退到后台后仍然持有音频后台模式，frpc 不会被系统挂起。
///
/// iOS 对普通 App 的后台执行只给约 30 秒（beginBackgroundTask），到点就挂起进程，
/// 隧道随之断开 —— 这正是手机上 frpc 每 60~90 秒掉一次的原因。
/// 声明 `UIBackgroundModes: audio` 并持续播放一段静音音频，系统会把 App 当作
/// 音频类应用继续调度，进程不被挂起，进程内的 frp 客户端就能一直保持连接。
///
/// 只在用户明确要求开隧道时启动，停止隧道时立刻释放，避免无谓占用音频会话。
final class AudioKeepAlive {
    static let shared = AudioKeepAlive()

    private var player: AVAudioPlayer?
    private var sessionActive = false

    private init() {}

    /// 开始播放静音音频（幂等）。
    @discardableResult
    func start() -> Bool {
        if let p = player, p.isPlaying {
            return true
        }
        guard configureSession() else { return false }
        guard let url = silentFileURL() else { return false }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.numberOfLoops = -1
            p.volume = 0
            p.prepareToPlay()
            guard p.play() else { return false }
            player = p
            observeInterruptions()
            return true
        } catch {
            return false
        }
    }

    /// 停止播放并释放音频会话。
    func stop() {
        player?.stop()
        player = nil
        if sessionActive {
            try? AVAudioSession.sharedInstance().setActive(false)
            sessionActive = false
        }
        NotificationCenter.default.removeObserver(self)
    }

    var isRunning: Bool {
        player?.isPlaying ?? false
    }

    // MARK: - private

    private func configureSession() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            sessionActive = true
            return true
        } catch {
            return false
        }
    }

    /// 生成一个 1 秒的 8kHz 单声道静音 WAV（体积 ~16KB），缓存到 tmp。
    private func silentFileURL() -> URL? {
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("kedazi-silence.wav")
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        let sampleRate: UInt32 = 8000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let numSamples = Int(sampleRate) * 1
        let dataSize = UInt32(numSamples * Int(channels) * Int(bitsPerSample / 8))

        var data = Data()
        func append(_ s: String) { data.append(s.data(using: .ascii) ?? Data()) }
        func append32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func append16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }

        append("RIFF")
        append32(36 + dataSize)
        append("WAVE")
        append("fmt ")
        append32(16)
        append16(1)                 // PCM
        append16(channels)
        append32(sampleRate)
        append32(sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8))
        append16(channels * (bitsPerSample / 8))
        append16(bitsPerSample)
        append("data")
        append32(dataSize)
        data.append(Data(count: Int(dataSize)))  // 全 0 = 静音

        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    private func observeInterruptions() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance()
        )
    }

    @objc private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .ended {
            _ = configureSession()
            player?.play()
        }
    }
}
