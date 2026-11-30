import Foundation
import WatchConnectivity

/// iOS side of the Apple Watch companion (beta lite): pushes Continue-listening snapshot via
/// `WCSession.updateApplicationContext` and handles Watch play → `antennapod://play` /
/// `PlaybackDeepLinkRouter`.
final class WatchCompanionBridge: NSObject {
    static let shared = WatchCompanionBridge()

    // MARK: - Lifecycle

    func activateIfNeeded() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if session.activationState == .notActivated {
            session.activate()
        }
    }

    /// Encode current App Group snapshot (or clear) into Watch applicationContext.
    func pushCurrentSnapshot() {
        activateIfNeeded()
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }

        var context: [String: Any] = [:]
        if let snap = WidgetContinueSnapshot.load(),
           let data = try? JSONEncoder().encode(snap) {
            context[WatchCompanionKeys.snapshotDataKey] = data
        } else {
            context[WatchCompanionKeys.snapshotDataKey] = Data()
        }
        do {
            try session.updateApplicationContext(context)
        } catch {
            // Best-effort; Watch may be unpaired / app not installed / unreachable.
        }
    }

    /// - Parameter completion: Called on main with whether audio is playing after the action.
    ///   Play only resumes an episode that is already loaded, so a Continue snapshot of an
    ///   unloaded episode reports `false` and the Watch must not claim playback.
    private func handleWatchMessage(_ message: [String: Any], completion: ((Bool) -> Void)? = nil) {
        guard let action = message[WatchCompanionKeys.actionKey] as? String,
              action == WatchCompanionKeys.playAction
        else {
            completion?(false)
            return
        }
        DispatchQueue.main.async {
            _ = PlaybackDeepLinkRouter.shared.handle(url: WidgetContinueSnapshot.playURL)
            completion?(PlaybackDeepLinkRouter.shared.playback?.isPlaying == true)
        }
    }
}

extension WatchCompanionBridge: WCSessionDelegate {
    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        if activationState == .activated {
            pushCurrentSnapshot()
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handleWatchMessage(message)
    }

    func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        handleWatchMessage(message) { isPlaying in
            replyHandler(["ok": isPlaying])
        }
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        handleWatchMessage(userInfo)
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        if session.isPaired, session.isWatchAppInstalled {
            pushCurrentSnapshot()
        }
    }
}

extension WatchCompanionBridge {
    func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        Task { @MainActor in
            let request = try? JSONDecoder().decode(WatchLibraryRequest.self, from: data)
            let reply = request.map(libraryReply) ?? .unavailable
            replyHandler((try? JSONEncoder().encode(reply)) ?? Data())
        }
    }

    @MainActor
    private func libraryReply(_ request: WatchLibraryRequest) -> WatchLibraryReply {
        guard let store = AppServices.store, let playback = AppServices.playback,
              let downloads = AppServices.downloads else { return .unavailable }
        switch request {
        case .list(let section, let feed, let offset):
            let builder = CarPlayListBuilder(store: store, downloads: downloads, settings: AppServices.settings,
                                             currentEpisode: nil, limit: 100)
            let rows: [WatchLibraryRow]
            switch section {
            case .queue:
                rows = store.queue.map {
                    WatchLibraryRow(feed: nil, episode: $0.id, title: $0.title,
                                    subtitle: store.displayTitle(containingEpisodeId: $0.id))
                }
            case .downloads:
                rows = downloads.downloads.sorted { ($0.episode.pubDateEpochMs ?? 0) > ($1.episode.pubDateEpochMs ?? 0) }
                    .prefix(100).map {
                        WatchLibraryRow(feed: $0.feedId, episode: $0.id, title: $0.episode.title, subtitle: $0.feedTitle)
                    }
            case .subscriptions:
                rows = SubscriptionsFeedOrder.sorted(store.feeds, by: AppServices.settings?.subscriptionsSort ?? .alphabetical, store: store)
                    .map { WatchLibraryRow(feed: $0.id, episode: nil, title: store.displayTitle(for: $0), subtitle: $0.author) }
            case .episodes:
                let downloaded = Set(downloads.downloads.map(\.id))
                var items: [(episode: PodcastEpisode, feed: UUID, title: String)] = []
                for feed in store.feeds {
                    let title = store.displayTitle(for: feed)
                    for ep in feed.episodes where ep.downloadUrl != nil || downloaded.contains(ep.id) {
                        items.append((ep, feed.id, title))
                    }
                }
                items.sort {
                    let lhs = $0.episode.pubDateEpochMs ?? 0
                    let rhs = $1.episode.pubDateEpochMs ?? 0
                    if lhs != rhs { return lhs > rhs }
                    if $0.feed != $1.feed { return $0.feed.uuidString < $1.feed.uuidString }
                    return $0.episode.id < $1.episode.id
                }
                rows = items.prefix(100).map {
                    WatchLibraryRow(feed: $0.feed, episode: $0.episode.id, title: $0.episode.title, subtitle: $0.title)
                }
            case .feed:
                guard let feed else { return .unavailable }
                rows = builder.feedEpisodeRows(feed).compactMap { row in
                    guard case .episode(let id) = row.target else { return nil }
                    return WatchLibraryRow(feed: feed, episode: id, title: row.title, subtitle: row.detail)
                }
            }
            return .page(from: rows, offset: offset)
        case .play(let section, let feed, let id):
            let episode: PodcastEpisode?
            switch section {
            case .queue: episode = store.queue.first { $0.id == id }
            case .downloads: episode = downloads.downloadedItem(forEpisodeId: id)?.episode
            case .feed, .episodes: episode = store.feeds.first { $0.id == feed }?.episodes.first { $0.id == id }
            case .subscriptions: return .unavailable
            }
            guard let episode, playback.play(episode: episode, fileURL: downloads.localURL(for: episode)) else {
                return .unavailable
            }
            return .started
        }
    }
}
