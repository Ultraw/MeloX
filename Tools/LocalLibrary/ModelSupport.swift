// Only for the CLT preview and isolated core checks; the full app uses its existing models.
import Foundation
struct Artist { let id: Int; let name: String }
struct Album {
    let id: Int; let name: String; var picURL: String? = nil
}
struct Song {
    let id: Int; let name: String; let artists: [Artist]; let album: Album?
    let durationMS: Int; var trackNumber: Int? = nil; var disc: String? = nil
}
struct PlaybackSource {
    let url: URL; let bitrate: Int?; let format: String?; var folderAccess: LocalMusicFolderAccess? = nil
}
