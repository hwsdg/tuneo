import Foundation
import AVFoundation
import MediaPlayer
import UIKit

/// Playback position lives in its own object so only the Now Playing screen redraws while it ticks.
final class PlaybackProgress: ObservableObject {
    @Published var time: Double = 0
}

/// Equalizer settings live in their own object so dragging a slider doesn't redraw the song lists.
final class EQState: ObservableObject {
    @Published var enabled: Bool = UserDefaults.standard.object(forKey: "eqEnabled") as? Bool ?? false
    @Published var gains: [Float] = {
        let saved = UserDefaults.standard.array(forKey: "eqGains") as? [Float]
        if let saved, saved.count == 10 { return saved }
        return Array(repeating: 0, count: 10)
    }()
}

enum RepeatMode: Int { case off, all, one }

struct EQPreset: Identifiable {
    let id: String
    let gains: [Float]
    var name: String { id }
}

final class PlayerManager: ObservableObject {
    static let bandFrequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let presets: [EQPreset] = [
        EQPreset(id: "Flat",         gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EQPreset(id: "Bass Boost",   gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        EQPreset(id: "Treble Boost", gains: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        EQPreset(id: "Vocal",        gains: [-2, -2, -1, 1, 3, 3, 2, 0, -1, -2]),
        EQPreset(id: "Rock",         gains: [4, 3, 2, 0, -1, -1, 1, 3, 4, 4]),
        EQPreset(id: "Pop",          gains: [-1, 1, 3, 4, 3, 0, -1, -1, 1, 2]),
        EQPreset(id: "Classical",    gains: [0, 0, 0, 0, 0, 0, -2, -2, -2, -4]),
        EQPreset(id: "Dance",        gains: [5, 4, 2, 0, 0, -2, -2, 0, 3, 4])
    ]

    @Published var queue: [Track] = []
    @Published var currentIndex: Int?
    @Published var isPlaying = false
    @Published var duration: Double = 0
    @Published var shuffle = false
    @Published var repeatMode: RepeatMode = .off
    @Published var errorMessage: String?

    let progress = PlaybackProgress()
    let eqState = EQState()

    var currentTime: Double {
        get { progress.time }
        set { progress.time = newValue }
    }

    var currentTrack: Track? {
        guard let i = currentIndex, queue.indices.contains(i) else { return nil }
        return queue[i]
    }

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let eq = AVAudioUnitEQ(numberOfBands: 10)
    private var file: AVAudioFile?
    private var sampleRate: Double = 44100
    private var startFrame: AVAudioFramePosition = 0
    private var generation = 0
    private var timer: Timer?
    private var nowArtwork: MPMediaItemArtwork?
    private var resumeAfterInterruption = false

    init() {
        engine.attach(node)
        engine.attach(eq)
        for (i, f) in Self.bandFrequencies.enumerated() {
            let b = eq.bands[i]
            b.filterType = .parametric
            b.frequency = f
            b.bandwidth = 1.0
            b.gain = eqState.gains[i]
            b.bypass = false
        }
        eq.bypass = !eqState.enabled
        engine.connect(node, to: eq, format: nil)
        engine.connect(eq, to: engine.mainMixerNode, format: nil)
        observeSystemEvents()
        setupRemoteCommands()
    }

    // MARK: Queue control

    func play(queue newQueue: [Track], startAt index: Int) {
        guard newQueue.indices.contains(index) else { return }
        queue = newQueue
        load(index: index, autoplay: true)
    }

    func playNext(_ track: Track) {
        guard let cur = currentIndex else { play(queue: [track], startAt: 0); return }
        queue.insert(track, at: min(cur + 1, queue.count))
    }

    func addToQueue(_ track: Track) {
        if currentIndex == nil { play(queue: [track], startAt: 0) } else { queue.append(track) }
    }

    private func load(index: Int, autoplay: Bool) {
        guard queue.indices.contains(index) else { return }
        let track = queue[index]
        do {
            let f = try AVAudioFile(forReading: track.url)
            activateSession()
            node.stop()
            file = f
            sampleRate = f.processingFormat.sampleRate
            duration = Double(f.length) / sampleRate
            currentTime = 0
            currentIndex = index
            connect(format: f.processingFormat)
            schedule(from: 0)
            loadArtwork(for: track)
            if autoplay {
                play()
            } else {
                isPlaying = false
                stopTimer()
                updateNowPlaying()
            }
        } catch {
            errorMessage = Lf("Can't play \"%@\".", track.title)
            if autoplay, index + 1 < queue.count { load(index: index + 1, autoplay: true) }
        }
    }

    func play() {
        guard file != nil else { return }
        activateSession()
        if !engine.isRunning {
            do { try engine.start() } catch {
                errorMessage = Lf("Audio engine error: %@", error.localizedDescription)
                return
            }
        }
        node.play()
        isPlaying = true
        startTimer()
        updateNowPlaying()
    }

    func pause() {
        node.pause()
        isPlaying = false
        stopTimer()
        updateNowPlaying()
    }

    func togglePlayPause() { if isPlaying { pause() } else { play() } }

    func next(auto: Bool = false) {
        guard !queue.isEmpty, let cur = currentIndex else { return }
        if auto && repeatMode == .one { load(index: cur, autoplay: true); return }
        if shuffle && queue.count > 1 {
            var i = cur
            while i == cur { i = Int.random(in: 0..<queue.count) }
            load(index: i, autoplay: true)
            return
        }
        if cur + 1 < queue.count {
            load(index: cur + 1, autoplay: true)
        } else if repeatMode == .all || !auto {
            load(index: 0, autoplay: true)
        } else {
            load(index: 0, autoplay: false)   // end of queue: stop on the first track
        }
    }

    func previous() {
        guard let cur = currentIndex else { return }
        if currentTime > 3 || cur == 0 { seek(to: 0) } else { load(index: cur - 1, autoplay: true) }
    }

    func seek(to seconds: Double) {
        guard file != nil else { return }
        let t = min(max(0, seconds), max(0, duration - 0.05))
        let was = isPlaying
        schedule(from: AVAudioFramePosition(t * sampleRate))
        currentTime = t
        if was {
            if !engine.isRunning { try? engine.start() }
            node.play()
        }
        updateNowPlaying()
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    // MARK: Equalizer

    func setGain(_ band: Int, _ value: Float) {
        guard eqState.gains.indices.contains(band) else { return }
        eqState.gains[band] = value
        eq.bands[band].gain = value
        UserDefaults.standard.set(eqState.gains, forKey: "eqGains")
    }

    func setEQEnabled(_ on: Bool) {
        eqState.enabled = on
        eq.bypass = !on
        UserDefaults.standard.set(on, forKey: "eqEnabled")
    }

    func apply(_ preset: EQPreset) {
        for (i, g) in preset.gains.enumerated() { setGain(i, g) }
    }

    // MARK: Engine plumbing

    private func connect(format: AVAudioFormat) {
        if engine.isRunning { engine.stop() }
        engine.connect(node, to: eq, format: format)
        engine.connect(eq, to: engine.mainMixerNode, format: format)
        engine.prepare()
    }

    private func schedule(from frame: AVAudioFramePosition) {
        guard let f = file else { return }
        generation += 1
        let gen = generation
        node.stop()
        let clamped = min(max(0, frame), max(0, f.length - 1))
        startFrame = clamped
        let remaining = AVAudioFrameCount(max(0, f.length - clamped))
        guard remaining > 0 else { return }
        node.scheduleSegment(f, startingFrame: clamped, frameCount: remaining, at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }   // ignore callbacks from stopped segments
                self.next(auto: true)
            }
        }
    }

    private func activateSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default)
        try? s.setActive(true)
    }

    private func startTimer() {
        stopTimer()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() { timer?.invalidate(); timer = nil }

    private func tick() {
        guard isPlaying, UIApplication.shared.applicationState == .active,
              let nt = node.lastRenderTime, let pt = node.playerTime(forNodeTime: nt) else { return }
        let t = (Double(startFrame) + Double(pt.sampleTime)) / pt.sampleRate
        currentTime = min(max(0, t), duration)
    }

    // MARK: System events

    private func observeSystemEvents() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            guard let self,
                  let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .began {
                self.resumeAfterInterruption = self.isPlaying
                if self.isPlaying { self.pause() }
            } else {
                let opts = (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                    .map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
                if opts.contains(.shouldResume), self.resumeAfterInterruption { self.play() }
                self.resumeAfterInterruption = false
            }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            guard let self,
                  let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            if reason == .oldDeviceUnavailable, self.isPlaying { self.pause() }   // headphones unplugged
        }
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, let f = self.file else { return }
            let was = self.isPlaying
            let t = self.currentTime
            self.connect(format: f.processingFormat)
            self.schedule(from: AVAudioFramePosition(t * self.sampleRate))
            if was { self.play() }
        }
    }

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        let commands: [MPRemoteCommand] = [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand, c.nextTrackCommand,
                                           c.previousTrackCommand, c.changePlaybackPositionCommand]
        for cmd in commands { cmd.isEnabled = true }
        c.playCommand.addTarget { [weak self] _ in DispatchQueue.main.async { self?.play() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in DispatchQueue.main.async { self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in DispatchQueue.main.async { self?.togglePlayPause() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in DispatchQueue.main.async { self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in DispatchQueue.main.async { self?.previous() }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            if let e = event as? MPChangePlaybackPositionCommandEvent {
                let p = e.positionTime
                DispatchQueue.main.async { self?.seek(to: p) }
            }
            return .success
        }
    }

    // MARK: Now Playing

    static func makeArtwork(_ img: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    }

    private func loadArtwork(for track: Track) {
        nowArtwork = nil
        Task { [weak self] in
            let img = await ArtworkLoader.image(for: track, maxPixel: 300)
            DispatchQueue.main.async {
                guard let self, let img, self.currentTrack?.id == track.id else { return }
                self.nowArtwork = Self.makeArtwork(img)
                self.updateNowPlaying()
            }
        }
    }

    private func updateNowPlaying() {
        guard let t = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artistName,
            MPMediaItemPropertyAlbumTitle: t.albumName,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let art = nowArtwork { info[MPMediaItemPropertyArtwork] = art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
