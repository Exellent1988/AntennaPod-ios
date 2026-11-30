import AndroidBackup
import Foundation

extension PodcastStore {
    func importAndroidLibrary(_ library: AndroidLibrary) throws -> (feeds: Int, episodes: Int, ambiguous: Int) {
        var mergedFeeds = feeds
        var tags = tagsByFeedId
        var preferences = feedSettingsById
        var states = playbackStates
        var archived = archivedAtById
        var stars = favoriteAtById
        var mergedQueue = queue
        var feedByKey: [String: Int] = [:]
        for (index, feed) in feeds.enumerated() {
            for key in feed.urlKeys where feedByKey[key] == nil { feedByKey[key] = index }
        }

        let itemsByFeed = Dictionary(grouping: library.items, by: \.feedID)
        var episodeByAndroidID: [Int64: PodcastEpisode] = [:]
        var newAndroidIDs = Set<Int64>()
        for source in library.feeds {
            let key = FeedURLKey.key(source.url)
            let index: Int
            if let existing = feedByKey[key] {
                index = existing
            } else {
                index = mergedFeeds.count
                feedByKey[key] = index
                let feed = PodcastFeed(id: UUID(), title: source.title, feedUrl: source.url, siteLink: source.link,
                                       imageUrl: source.image, descriptionText: source.description,
                                       author: source.author, language: source.language, episodes: [])
                mergedFeeds.append(feed)
                if let title = source.customTitle { preferences[feed.id] = FeedSettings(customTitle: title) }
            }
            let uuid = mergedFeeds[index].id
            if !source.tags.isEmpty { tags[uuid] = FeedTags.uniqueSorted((tags[uuid] ?? []) + source.tags) }
            var byID: [String: PodcastEpisode] = [:]
            var byMedia: [String: PodcastEpisode] = [:]
            var repeatedMedia = Set<String>()
            for episode in mergedFeeds[index].episodes {
                byID[episode.id] = episode
                if let url = episode.downloadUrl, byMedia.updateValue(episode, forKey: url) != nil {
                    repeatedMedia.insert(url)
                }
            }
            let items = itemsByFeed[source.id] ?? []
            var identifierByMedia: [String: String] = [:]
            for item in items {
                if let url = item.mediaURL, let previous = identifierByMedia.updateValue(item.identifier, forKey: url),
                   previous != item.identifier { repeatedMedia.insert(url) }
            }
            for item in items {
                if let existing = byID[item.identifier] ?? item.mediaURL.flatMap({ repeatedMedia.contains($0) ? nil : byMedia[$0] }) {
                    episodeByAndroidID[item.id] = existing
                    continue
                }
                let episode = PodcastEpisode(id: item.identifier, title: item.title, link: item.link,
                                             pubDateEpochMs: item.published, downloadUrl: item.mediaURL,
                                             mimeType: item.mimeType, size: item.size, transcriptUrl: item.transcriptURL,
                                             transcriptType: item.transcriptType, chapters: item.chapters.map {
                                                 PodcastChapter(title: $0.title, startTimeSeconds: $0.startSeconds,
                                                                href: $0.link, imageUrl: $0.image)
                                             }, podcastIndexChapterUrl: item.chapterURL, descriptionText: item.description,
                                             durationSeconds: item.duration, imageUrl: item.image)
                mergedFeeds[index].episodes.append(episode)
                byID[episode.id] = episode
                if let url = episode.downloadUrl { byMedia[url] = episode }
                episodeByAndroidID[item.id] = episode
                newAndroidIDs.insert(item.id)
            }
        }

        var owner: [String: UUID] = [:]
        var ambiguous = Set<String>()
        for feed in mergedFeeds {
            for episode in feed.episodes {
                if let previous = owner.updateValue(feed.id, forKey: episode.id), previous != feed.id {
                    ambiguous.insert(episode.id)
                }
            }
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        var skippedIDs = Set<String>()
        for item in library.items {
            guard let episode = episodeByAndroidID[item.id] else { continue }
            let hasProgress = item.position > 0 || item.played || item.lastPlayed != nil || item.listenedMediaSeconds > 0
            let isFavorite = library.favorites.contains(item.id)
            let dismissed = item.dismissedFromInbox && newAndroidIDs.contains(item.id)
            guard hasProgress || isFavorite || dismissed else { continue }
            guard !ambiguous.contains(episode.id) else { skippedIDs.insert(episode.id); continue }
            if hasProgress, states[episode.id] == nil {
                var state = EpisodePlaybackState(positionSeconds: item.position, durationSeconds: item.duration,
                                                 isPlayed: item.played, updatedAtEpochMs: item.lastPlayed ?? 0,
                                                 lastPlayedAtEpochMs: item.lastPlayed)
                if item.listenedMediaSeconds > 0 { state.listenedMediaSeconds = item.listenedMediaSeconds }
                states[episode.id] = state
            }
            if dismissed, archived[episode.id] == nil { archived[episode.id] = now }
            if isFavorite, stars[episode.id] == nil { stars[episode.id] = now }
        }
        var queued = Set(queue.map(\.id))
        for id in library.queue {
            guard let episode = episodeByAndroidID[id] else { continue }
            guard !ambiguous.contains(episode.id) else { skippedIDs.insert(episode.id); continue }
            if queued.insert(episode.id).inserted { mergedQueue.append(episode) }
        }

        let addedFeeds = mergedFeeds.count - feeds.count
        let result = (addedFeeds, newAndroidIDs.count, skippedIDs.count)
        let catalogChanged = addedFeeds > 0 || !newAndroidIDs.isEmpty
        let encoder = JSONEncoder()
        var files: [(String, Data)] = []
        if catalogChanged { files.append(("feeds.json", try encoder.encode(mergedFeeds))) }
        if mergedQueue.count != queue.count { files.append(("queue.json", try encoder.encode(mergedQueue))) }
        if states.count != playbackStates.count { files.append(("playback.json", try encoder.encode(states))) }
        if stars.count != favoriteAtById.count { files.append(("favorites.json", try encoder.encode(stars))) }
        if archived.count != archivedAtById.count { files.append(("archived.json", try encoder.encode(archived))) }
        if preferences.count != feedSettingsById.count {
            let raw = Dictionary(uniqueKeysWithValues: preferences.map { ($0.key.uuidString, $0.value) })
            files.append(("feed-settings.json", try encoder.encode(raw)))
        }
        if tags != tagsByFeedId {
            let raw = Dictionary(uniqueKeysWithValues: tags.map { ($0.key.uuidString, $0.value) })
            files.append(("feed-tags.json", try encoder.encode(raw)))
        }
        guard !files.isEmpty else { return result }
        try DataBackupService.replacePersistenceFiles(files)
        if catalogChanged { feeds = mergedFeeds }
        if preferences.count != feedSettingsById.count { feedSettingsById = preferences }
        if tags != tagsByFeedId { tagsByFeedId = tags }
        if stars.count != favoriteAtById.count { favoriteAtById = stars }
        if archived.count != archivedAtById.count { archivedAtById = archived }
        if states.count != playbackStates.count { playbackStates = states }
        if mergedQueue.count != queue.count { queue = mergedQueue } else { publishWidgetSnapshot() }
        return result
    }
}
