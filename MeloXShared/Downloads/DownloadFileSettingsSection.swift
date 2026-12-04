import SwiftUI

struct DownloadFileSettingsSection: View {
    @Bindable var settings: AppSettings

    private var preview: String {
        DownloadFileNaming.relativePath(metadata: .init(id: 186016, title: "七里香", artist: "周杰伦", album: "七里香", track: 2, disc: "1"),
            preferences: settings.downloadFilePreferences, extension: "flac")
    }

    var body: some View {
        Section {
            Picker("ui.downloads.files.directory_layout", selection: $settings.downloadOrganizesByAlbum) {
                Text("ui.downloads.files.flat").tag(false)
                Text("ui.downloads.files.by_album").tag(true)
            }
            TextField("ui.downloads.files.filename_template", text: $settings.downloadFilenameTemplate)
                .autocorrectionDisabled()
            Text("ui.downloads.files.tokens").font(.caption).foregroundStyle(.secondary)
            if !DownloadFileNaming.unsupportedTokens(in: settings.downloadFilenameTemplate).isEmpty {
                Text("ui.downloads.files.invalid_template").font(.caption).foregroundStyle(.orange)
            }
            LabeledContent("ui.downloads.files.preview") {
                Text(preview).font(.callout.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("ui.downloads.files.reset_template") {
                settings.downloadFilenameTemplate = DownloadFilePreferences.defaultTemplate
            }
        } header: {
            Text("ui.downloads.files.section")
        } footer: {
            Text("ui.downloads.files.footer")
        }
    }
}
