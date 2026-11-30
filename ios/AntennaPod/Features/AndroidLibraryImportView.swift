import AndroidBackup
import SwiftUI
import UniformTypeIdentifiers

struct AndroidLibraryImportView: View {
    @EnvironmentObject private var store: PodcastStore
    @EnvironmentObject private var parental: ParentalControls
    @State private var showPicker = false
    @State private var showPIN = false
    @State private var loading = false
    @State private var preview: AndroidLibrary?
    @State private var message: String?
    @State private var errorText: String?

    var body: some View {
        Form {
            Section {
                Button("Choose Android database…") { showPicker = true }
                    .disabled(loading)
                if loading { ProgressView() }
            } footer: {
                Text("Choose the .db file exported by AntennaPod on Android. Subscriptions, episodes, playback positions, played status, favorites, queue and tags can be imported. Downloaded files stay on the Android device.")
            }
            if let preview {
                Section {
                    LabeledContent("Subscriptions", value: preview.feeds.count.formatted())
                    LabeledContent("Episodes", value: preview.items.count.formatted())
                    if preview.skippedFeeds > 0 {
                        LabeledContent("Skipped local or unsupported feeds", value: preview.skippedFeeds.formatted())
                    }
                    Button("Add to my library") {
                        if parental.needsPINForAddDiscover { showPIN = true } else { apply(preview) }
                    }
                } footer: {
                    Text("Existing playback progress is kept. New queue entries are appended in Android order, subject to your queue sorting setting.")
                }
            }
            if let message { Text(message) }
            if let errorText { Text(errorText).foregroundStyle(.red) }
        }
        .navigationTitle("Import Android backup")
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): read(url)
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { errorText = error.localizedDescription }
            }
        }
        .sheet(isPresented: $showPIN) {
            ParentalPINPromptSheet(
                title: String(localized: "Parental controls"),
                message: String(localized: "Enter your PIN to add or discover podcasts."),
                onCancel: { showPIN = false },
                onSuccess: { pin in
                    guard parental.unlockSession(with: pin) else { return false }
                    showPIN = false
                    if let preview { apply(preview) }
                    return true
                }
            )
        }
    }

    private func read(_ url: URL) {
        preview = nil
        message = nil
        errorText = nil
        loading = true
        Task {
            defer { loading = false }
            do {
                preview = try await Task.detached(priority: .userInitiated) {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    return try AndroidLibrary(contentsOf: url)
                }.value
            } catch AndroidLibrary.ReadError.noSubscriptions {
                errorText = String(localized: "This backup contains no subscribed HTTP or HTTPS feeds.")
            } catch {
                errorText = String(localized: "Could not read the Android AntennaPod database. Choose an exported .db file.")
            }
        }
    }

    private func apply(_ library: AndroidLibrary) {
        do {
            let added = try store.importAndroidLibrary(library)
            message = String(localized: "Added \(added.feeds) subscriptions and \(added.episodes) episodes.")
            if added.ambiguous > 0 {
                message = (message ?? "") + " " + String(localized: "Skipped activity for \(added.ambiguous) episode IDs shared by multiple podcasts.")
            }
            errorText = nil
            preview = nil
        } catch {
            errorText = error.localizedDescription
        }
    }
}
