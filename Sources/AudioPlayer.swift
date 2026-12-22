import Foundation
import AVFoundation
import MediaPlayer
import UIKit

/// Отдельный объект только для полоски прогресса, чтобы Cover Flow не перерисовывался при воспроизведении
final class PlaybackClock: ObservableObject {
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
}

final class AudioPlayer: ObservableObject {
    @Published var currentTrack: Track?
    @Published var isPlaying: Bool = false

    let clock = PlaybackClock()

    var onNextTrack: (() -> Void)?
    var onPreviousTrack: (() -> Void)?

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var isScrubbing = false
    private var isTimeUpdatesEnabled = true
    private var currentCover: UIImage?
    private var audioSessionConfigured = false

    init() {
        player.automaticallyWaitsToMinimizeStalling = false
        configureRemoteCommands()
        observeInterruptions()
        installTimeObserver()
    }

    deinit {
        removeTimeObserver()
        if let obs = endObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = interruptionObserver { NotificationCenter.default.removeObserver(obs) }
    }

    func setTimeUpdatesEnabled(_ enabled: Bool) {
        guard isTimeUpdatesEnabled != enabled else { return }
        isTimeUpdatesEnabled = enabled
        if enabled {
            syncClockFromPlayer()
            installTimeObserver()
        } else {
            removeTimeObserver()
        }
    }

    func load(track: Track, url: URL, cover: UIImage?, autoPlay: Bool) {
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }

        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)

        currentTrack = track
        currentCover = cover
        clock.currentTime = 0

        let rawDuration = item.asset.duration.seconds
        clock.duration = (rawDuration.isFinite && rawDuration > 0) ? rawDuration : 0

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.onNextTrack?()
        }

        if autoPlay {
            play()
        } else {
            player.pause()
            isPlaying = false
            updateNowPlayingInfo()
        }
    }

    func updateMetadata(for track: Track, cover: UIImage?) {
        guard currentTrack?.id == track.id else { return }
        currentTrack = track
        currentCover = cover
        updateNowPlayingInfo()
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard currentTrack != nil else { return }
        activateAudioSessionIfNeeded()
        player.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    func pause() {
        player.pause()
        isPlaying = false
        syncClockFromPlayer()
        updateNowPlayingInfo()
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentTrack = nil
        currentCover = nil
        isPlaying = false
        clock.currentTime = 0
        clock.duration = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func beginScrubbing() {
        isScrubbing = true
    }

    func scrub(to seconds: Double) {
        clock.currentTime = max(0, min(seconds, clock.duration))
    }

    func endScrubbing(at seconds: Double) {
        let clamped = max(0, min(seconds, clock.duration))
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                self?.isScrubbing = false
                self?.clock.currentTime = clamped
                self?.updateNowPlayingInfo()
            }
        }
    }

    // MARK: - Background Audio & Lock Screen

    private func activateAudioSessionIfNeeded() {
        let session = AVAudioSession.sharedInstance()
        if !audioSessionConfigured {
            try? session.setCategory(.playback, mode: .default, options: [])
            audioSessionConfigured = true
        }
        try? session.setActive(true)
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            self?.play()
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            self?.pause()
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.togglePlayPause()
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.onNextTrack?()
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            self?.onPreviousTrack?()
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self = self,
                  let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            self.endScrubbing(at: posEvent.positionTime)
            return .success
        }
    }

    private func installTimeObserver() {
        guard timeObserver == nil else { return }
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self = self, !self.isScrubbing else { return }
            let sec = time.seconds
            if sec.isFinite && sec >= 0 {
                self.clock.currentTime = sec
            }
            if let itemDuration = self.player.currentItem?.duration.seconds,
               itemDuration.isFinite && itemDuration > 0 {
                self.clock.duration = itemDuration
            }
        }
    }

    private func removeTimeObserver() {
        if let obs = timeObserver {
            player.removeTimeObserver(obs)
            timeObserver = nil
        }
    }

    private func syncClockFromPlayer() {
        let sec = player.currentTime().seconds
        if sec.isFinite && sec >= 0 {
            clock.currentTime = sec
        }
        if let itemDuration = player.currentItem?.duration.seconds,
           itemDuration.isFinite && itemDuration > 0 {
            clock.duration = itemDuration
        }
    }

    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }

            switch type {
            case .began:
                self?.pause()
            case .ended:
                if let optVal = info[AVAudioSessionInterruptionOptionKey] as? UInt {
                    let options = AVAudioSession.InterruptionOptions(rawValue: optVal)
                    if options.contains(.shouldResume) {
                        self?.play()
                    }
                }
            @unknown default:
                break
            }
        }
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        let elapsed = player.currentTime().seconds
        let safeElapsed = (elapsed.isFinite && elapsed >= 0) ? elapsed : clock.currentTime

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.collectionName,
            MPMediaItemPropertyPlaybackDuration: clock.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: safeElapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]

        if let cover = currentCover {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cover.size) { _ in cover }
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
