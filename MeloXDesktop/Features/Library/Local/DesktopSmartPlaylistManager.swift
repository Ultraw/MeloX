import SwiftUI

struct DesktopSmartPlaylistManager: View {
    private enum Navigation { case close, new, select(UUID) }
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: DesktopLibraryModel
    @State private var draft: LocalSmartPlaylist
    @State private var baseline: LocalSmartPlaylist
    @State private var saving = false
    @State private var pendingNavigation: Navigation?
    @State private var deleting: LocalSmartPlaylist?

    init(model: DesktopLibraryModel) {
        self.model = model
        let first = model.snapshot.smartPlaylists.first ?? LocalSmartPlaylist()
        _draft = State(initialValue: first); _baseline = State(initialValue: first)
    }
    private var isNew: Bool { !model.snapshot.smartPlaylists.contains { $0.id == draft.id } }
    private var hasChanges: Bool { draft != baseline }
    private var readOnly: Bool { model.snapshot.readOnlyReason != nil }
    private var selectedID: Binding<UUID?> {
        Binding(get: { isNew ? nil : draft.id }, set: { if let id = $0, id != draft.id { navigate(.select(id)) } })
    }
    private var matchCount: Int { model.snapshot.tracks.filter { draft.matches($0, now: model.now, rating: model.snapshot.rating(for: $0)) }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("智能歌单管理").font(.title2.bold())
                Spacer()
                Text("\(model.snapshot.smartPlaylists.count) 个智能歌单").foregroundStyle(.secondary)
            }
            HSplitView {
                VStack(spacing: 10) {
                    List(model.snapshot.smartPlaylists, selection: selectedID) { playlist in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(playlist.name).lineLimit(2)
                            Text("\(playlist.rules.count) 个条件 · \(playlist.match == .all ? "全部满足" : "任一满足")")
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 5).tag(playlist.id)
                    }.overlay {
                        if model.snapshot.smartPlaylists.isEmpty {
                            Text("还没有智能歌单\n点击下方新增").multilineTextAlignment(.center).foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Button("新增", systemImage: "plus") { navigate(.new) }.disabled(readOnly || saving)
                        Button("删除", systemImage: "minus") { deleting = draft }.disabled(isNew || readOnly || saving)
                        Spacer()
                    }
                }.frame(minWidth: 190, idealWidth: 220, maxWidth: 250)
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(isNew ? "新增智能歌单" : "编辑智能歌单").font(.headline)
                        Spacer()
                        if hasChanges { Text("有未保存修改").font(.caption).foregroundStyle(.secondary) }
                    }
                    SmartPlaylistRuleForm(draft: $draft).disabled(readOnly || saving)
                    HStack {
                        Text(draft.isValid ? "当前匹配 \(matchCount) 首歌曲" : "请完善名称和筛选条件")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("放弃修改") { draft = baseline }.disabled(!hasChanges || saving)
                        Button(isNew ? "创建歌单" : "保存修改") { save() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(readOnly || saving || !draft.isValid || (!isNew && !hasChanges))
                    }
                }.padding(.leading, 20).frame(minWidth: 590, maxWidth: .infinity, alignment: .topLeading)
            }.disabled(saving)
            HStack {
                if readOnly { Text("曲库处于只读恢复模式，暂不能修改歌单。").font(.caption).foregroundStyle(.secondary) }
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("完成") { navigate(.close) }.keyboardShortcut(.cancelAction).disabled(saving)
            }
        }.padding(24).frame(width: 940, height: 520)
            .interactiveDismissDisabled(hasChanges || saving)
            .confirmationDialog("放弃未保存的修改？", isPresented: Binding(get: { pendingNavigation != nil }, set: { if !$0 { pendingNavigation = nil } })) {
                Button("放弃修改", role: .destructive) {
                    if let navigation = pendingNavigation { pendingNavigation = nil; apply(navigation) }
                }
                Button("继续编辑", role: .cancel) { pendingNavigation = nil }
            }
            .confirmationDialog("删除智能歌单“\(deleting?.name ?? "")”？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("删除歌单", role: .destructive) {
                    guard let target = deleting else { return }
                    deleting = nil; saving = true
                    Task {
                        defer { saving = false }
                        if await model.deletePlaylist(target.id) {
                            let next = model.snapshot.smartPlaylists.first ?? LocalSmartPlaylist()
                            draft = next; baseline = next
                        }
                    }
                }
                Button("取消", role: .cancel) { deleting = nil }
            } message: { Text("只删除该歌单和筛选条件，音乐文件会保留。") }
            .alert("歌单未能保存", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
                Button("好") { model.error = nil }
            } message: { Text(model.error ?? "") }
    }
    private func save() {
        saving = true
        var updated = draft
        updated.name = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.modifiedAt = Date()
        Task {
            defer { saving = false }
            if await model.save(updated) { draft = updated; baseline = updated }
        }
    }
    private func navigate(_ action: Navigation) {
        if hasChanges { pendingNavigation = action } else { apply(action) }
    }
    private func apply(_ action: Navigation) {
        switch action {
        case .close: dismiss()
        case .new:
            draft = LocalSmartPlaylist(); baseline = draft
        case .select(let id):
            if let playlist = model.snapshot.smartPlaylists.first(where: { $0.id == id }) {
                draft = playlist; baseline = playlist
            }
        }
    }
}
