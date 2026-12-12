import SwiftUI

struct DesktopLibraryRefreshReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: DesktopLibraryModel
    @State private var removalError: String?
    private var report: LocalLibraryRefreshReport { model.refreshReport }
    private var problems: [LocalLibraryRefreshReport.Problem] { model.refreshProblems }
    private var failedTracks: [LocalTrack] { LocalLibraryRefreshReport.removableTracks(for: problems, in: model.snapshot) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("曲库刷新报告").font(.title2.bold())
                    Text("\(model.snapshot.tracks.count) 首歌曲 · \(Set(model.snapshot.tracks.map { $0.displayTrack.albumID }).count) 张专辑")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(24)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    scanSummary
                    cloudSummary
                    if let reason = model.snapshot.readOnlyReason {
                        Text("曲库只读：" + reason).foregroundStyle(.orange).textSelection(.enabled)
                    }
                    if problems.isEmpty {
                        Label("没有待处理的问题", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    } else {
                        Text("\(problems.count) 项待处理问题").font(.headline)
                        ForEach(problems) { problem in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(problem.title).fontWeight(.semibold)
                                    Spacer()
                                    Text(problem.kind.rawValue).font(.caption).foregroundStyle(.secondary)
                                    if let track = model.snapshot.tracks.first(where: { $0.fileURL.path == problem.path }) {
                                        Button("从曲库移除", systemImage: "minus.circle") {
                                            Task { await remove([track]) }
                                        }.controlSize(.small)
                                            .disabled(model.busy || model.snapshot.readOnlyReason != nil)
                                            .help("仅移除曲库记录，磁盘文件保留；可从“已移除曲目”恢复。")
                                    }
                                }
                                Text(problem.detail).foregroundStyle(.secondary)
                                if !problem.path.isEmpty {
                                    Text(problem.path).font(.caption).foregroundStyle(.tertiary)
                                }
                            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            Divider()
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }
            Divider()
            HStack {
                Button("一键移除报错曲目（\(failedTracks.count)）", systemImage: "minus.circle.fill") {
                    let tracks = failedTracks
                    Task { await remove(tracks) }
                }
                .disabled(failedTracks.isEmpty || model.busy || model.snapshot.readOnlyReason != nil)
                .help("将报告中的 \(failedTracks.count) 首报错曲目从曲库移除，保留磁盘文件；可从“已移除曲目”恢复。")
                if model.busy { ProgressView().controlSize(.small); Text(model.activity).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("重新刷新", systemImage: "arrow.clockwise") { model.scan() }.disabled(model.busy)
            }.padding(18)
        }.frame(width: 680, height: 610)
            .alert("移除未完成", isPresented: Binding(get: { removalError != nil }, set: { if !$0 { removalError = nil } })) {
                Button("好", role: .cancel) { removalError = nil }
            } message: { Text(removalError ?? "") }
    }
    private func remove(_ tracks: [LocalTrack]) async {
        guard !tracks.isEmpty else { return }
        let title = tracks.count == 1 ? tracks[0].title : "报错曲目"
        let removed = await model.remove(.init(scope: .songs, title: title, tracks: tracks), trash: false)
        if !removed { removalError = model.error ?? "曲库暂未就绪，请重试。"; model.error = nil }
    }
    @ViewBuilder private var scanSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("本地扫描").font(.headline)
            if let scan = report.scan {
                Text(scan.date, format: .dateTime.year().month().day().hour().minute().second()).font(.caption).foregroundStyle(.secondary)
                Text("新增 \(scan.added) 首 · 更新 \(scan.updated) 首 · 未变 \(scan.unchanged) 首 · 扫描问题 \(scan.issues.count) 项")
                Text("发现 \(scan.discovered) 个音频文件" + (scan.cancelled ? " · 本次刷新已取消，结果不完整" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(model.busy ? "正在扫描…" : "尚无本次安装后的扫描记录；下方列出曲库中已知的问题。")
                    .foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private var cloudSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("网易云收藏同步").font(.headline)
            if let cloud = report.cloud {
                Text(cloud.date, format: .dateTime.year().month().day().hour().minute().second()).font(.caption).foregroundStyle(.secondary)
                if cloud.completed {
                    Text("云端收藏 \(cloud.favorites) 首 · 本地关联 \(cloud.matched) 首 · 本次新增关联 \(cloud.newlyMatched) 首")
                    Text("收藏标记新增 \(cloud.added) 首 · 取消 \(cloud.removed) 首 · 未关联 \(cloud.localOnly) 首")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !cloud.issues.isEmpty {
                    Text("本次同步未完成，具体原因见下方问题列表。").foregroundStyle(.orange)
                }
                if let note = cloud.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                Text("未关联曲目保留本地收藏，不计为同步失败。").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("尚无同步记录。").foregroundStyle(.secondary)
            }
        }
    }
}
