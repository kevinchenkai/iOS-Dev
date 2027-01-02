import AppKit
import CleanCore
import SwiftUI

/// “大目录”和“空间增长”共用的外壳：没有结果时怎么开始、正在统计时显示什么
private struct SpacePage<Content: View>: View {
    let needed: Int
    let illustration: String
    let emptyTitle: String
    let emptyText: String
    @ViewBuilder let content: (SpaceSnapshot) -> Content
    @Environment(SpaceModel.self) private var model

    var body: some View {
        Group {
            if let progress = model.progress {
                VStack(spacing: 10) {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .frame(width: 280)
                    Text("正在统计，通常要半分钟到一分钟")
                        .font(.headline)
                    Text(progress.isEmpty ? " " : "~/" + progress)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.history == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let latest = model.latest, model.history!.snapshots.count >= needed {
                content(latest)
            } else {
                EmptyState(illustration: illustration, symbol: "chart.bar.xaxis", title: emptyTitle, text: emptyText) {
                    Button(model.latest == nil ? "开始统计" : "再统计一次") { model.start() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .task { await model.load() }
        .alert("空间统计", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.dismissProblem() } })) {
            Button("好") { model.dismissProblem() }
        } message: {
            Text(model.problem ?? "")
        }
        .toolbar {
            if model.isScanning {
                Button("停止", systemImage: "stop.fill") { model.cancel() }
            } else {
                Button("重新统计", systemImage: "arrow.clockwise") { model.start() }
                    .keyboardShortcut("r")
                    .help("重新统计（⌘R）")
            }
        }
    }
}

/// 哪些地方没有统计，点开才看
private struct UncountedInfo: View {
    var unreadable: [String] = []
    @State private var isShown = false

    var body: some View {
        Button("没有统计的是哪些", systemImage: "info.circle") { isShown = true }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("没有统计的是哪些")
            .popover(isPresented: $isShown, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(uncountedNote)
                    if !unreadable.isEmpty {
                        Text("另外有 \(unreadable.count) 个位置读不到，大小没有算进去：")
                        ScrollView {
                            Text(unreadable.map { "~/" + $0 }.joined(separator: "\n"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 160)
                    }
                }
                .padding(16)
                .frame(width: 360)
            }
    }
}

private let uncountedNote = "没有统计的：系统、Work、桌面、文稿、下载、照片、影片、音乐、邮件、信息、通讯录、日历、废纸篓，以及应用的沙盒数据（微信聊天记录等）。这些位置 iCleaner 不进去看。"

// MARK: - 大目录

struct ReportView: View {
    @Environment(SpaceModel.self) private var model
    @State private var question: FolderQuestion?

    var body: some View {
        SpacePage(needed: 1, illustration: "empty-scan", emptyTitle: "还没有统计过", emptyText: "看看主目录里哪些目录最大。只读取大小，不提供删除。") { snapshot in
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(snapshot.homeBytes.formattedSize)
                                .font(.title.weight(.semibold))
                            Text("主目录")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let rest = snapshot.uncountedBytes {
                                Text("磁盘上另有约 \(rest.formattedSize) 没有统计")
                                    .foregroundStyle(.secondary)
                            }
                            UncountedInfo(unreadable: snapshot.unreadable)
                        }
                        Text("\(snapshot.takenAt.formatted(date: .abbreviated, time: .shortened)) 统计。只列出 100 MB 以上的目录，这里不提供删除。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
                .listRowSeparator(.hidden)
                Section {
                    OutlineGroup(snapshot.largeFolders(), children: \.children) { folder in
                        FolderRow(folder: folder, share: Double(folder.bytes) / Double(max(snapshot.homeBytes, 1))) { ask(folder, snapshot) }
                    }
                }
            }
        }
        .sheet(item: $question) { QuestionSheet(question: $0) }
    }

    private func ask(_ folder: SpaceFolder, _ snapshot: SpaceSnapshot) {
        let change = model.compared.flatMap { old in old.change(of: folder.path, to: snapshot).map { (since: old.takenAt, bytes: $0) } }
        question = FolderQuestion(folder, takenAt: snapshot.takenAt, growth: change)
    }
}

private struct FolderRow: View {
    let folder: SpaceFolder
    /// 占主目录的几成
    let share: Double
    let onAsk: () -> Void

    /// 里面各级看上级的说明就够了，只在最外层说“不认识”
    private var note: String? {
        FolderGuide.note(for: folder.path) ?? (folder.path.components.count == 1 ? "不认识这个目录。先弄清是什么再决定，可以点右边的“问 AI”" : nil)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.path.components.last!)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder.path.displayPath)
                if let note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 5) {
                Text(folder.bytes.formattedSize)
                    .fontWeight(.medium)
                    .monospacedDigit()
                ShareBar(fraction: share, color: Theme.home)
            }
            .help("占统计到的 \(share.formatted(.percent.precision(.fractionLength(0...1))))")
            Button("在访达中显示", systemImage: "folder") { Finder.reveal(folder.path) }
                .help("在访达中显示")
            Button("问 AI", systemImage: "text.bubble", action: onAsk)
                .help("生成一段可以复制给 AI 的说明")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.vertical, 2)
    }
}

/// 先看清楚要复制什么，再复制
private struct QuestionSheet: View {
    let question: FolderQuestion
    @State private var isRedacted = true
    @State private var isCopied = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("复制给 AI")
                .font(.title3.weight(.semibold))
            Text("iCleaner 不联网，只放进剪贴板，由你粘贴到自己用的 AI 里。复制之前请看一遍。")
                .foregroundStyle(.secondary)
            ScrollView {
                Text(question.text(isRedacted: isRedacted))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
            Toggle("隐去用户名、邮箱、项目路径和编号", isOn: $isRedacted)
                .onChange(of: isRedacted) { isCopied = false }
            HStack {
                Spacer()
                Button("关闭", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isCopied ? "已复制" : "复制") {
                    NSPasteboard.general.clearContents()
                    isCopied = NSPasteboard.general.setString(question.text(isRedacted: isRedacted), forType: .string)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 560, height: 460)
    }
}

// MARK: - 空间增长

struct GrowthView: View {
    @Environment(SpaceModel.self) private var model

    var body: some View {
        @Bindable var model = model
        SpacePage(needed: 2, illustration: "empty-growth", emptyTitle: "还不能对比", emptyText: "至少要统计过两次才能对比。隔几天再统计一次，就能看出哪个目录变大了。") { latest in
            List {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if let growth = model.growth {
                                Text(growth.usedChange?.formattedChange ?? "无法读取")
                                    .font(.title.weight(.semibold))
                                Text("磁盘已用")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("和这一次比", selection: Binding(get: { model.compared?.takenAt }, set: { model.baseline = $0 })) {
                                ForEach(model.earlier, id: \.takenAt) { Text($0.takenAt.formatted(date: .abbreviated, time: .shortened)).tag(Optional($0.takenAt)) }
                            }
                            .fixedSize()
                        }
                        if let growth = model.growth { GrowthSummary(growth: growth) }
                        Text(footnote(latest))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
                .listRowSeparator(.hidden)
                if let growth = model.growth {
                    changes("变大的", growth.changes.filter { $0.bytes > 0 })
                    changes("变小的", growth.changes.filter { $0.bytes < 0 }.reversed())
                    if growth.changes.isEmpty { Text("没有哪个目录变化超过 50 MB。").foregroundStyle(.secondary) }
                } else {
                    Text("这两次的统计方法不同，不能对比。请选另一次。").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func footnote(_ latest: SpaceSnapshot) -> String {
        var notes = ["最近一次统计：\(latest.takenAt.formatted(date: .abbreviated, time: .shortened))。"]
        if let count = model.growth?.unclear.count, count > 0 { notes.append("有 \(count) 个位置只有一次能读到，受它们影响的零散变化没有列出。") }
        if let damaged = model.history?.damaged, damaged > 0 { notes.append("有 \(damaged) 份以前的统计读不懂，没有用来对比。") }
        return notes.joined()
    }

    @ViewBuilder private func changes(_ title: String, _ changes: [SpaceGrowth.Change]) -> some View {
        if !changes.isEmpty {
            let largest = changes.map { abs($0.bytes) }.max() ?? 1
            Section(title) { ForEach(changes) { ChangeRow(change: $0, share: Double(abs($0.bytes)) / Double(largest)) } }
        }
    }
}

/// 多用的空间去了哪里。颜色和磁盘格子图一致
private struct GrowthSummary: View {
    let growth: SpaceGrowth

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            figure("主目录", Theme.home, growth.homeChange)
            figure("交换文件", Theme.swap, growth.swapChange)
            figure("没有统计", Theme.other, growth.uncountedChange) { UncountedInfo() }
        }
    }

    private func figure(_ title: String, _ color: Color, _ bytes: Int64?, @ViewBuilder info: () -> some View = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(color)
                    .frame(width: 10, height: 10)
                Text(title)
                    .foregroundStyle(.secondary)
                info()
            }
            .font(.callout)
            Text(bytes?.formattedChange ?? "无法读取")
                .font(.title3.weight(.medium))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ChangeRow: View {
    let change: SpaceGrowth.Change
    /// 和同一组里变化最大的比
    let share: Double

    private var title: String {
        guard let path = change.path else { return "主目录里的零散变化" }
        return path.displayPath + (change.isRemainder ? "（其余部分）" : "")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(title)
                if let note = change.path.flatMap(FolderGuide.note) {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 16)
            if !change.isRemainder {
                Text("\(change.before.formattedSize) → \(change.after.formattedSize)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            VStack(alignment: .trailing, spacing: 5) {
                Text(change.bytes.formattedChange)
                    .fontWeight(.medium)
                    .monospacedDigit()
                ShareBar(fraction: share, color: Theme.home)
            }
            if let path = change.path {
                Button("在访达中显示", systemImage: "folder") { Finder.reveal(path) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("在访达中显示")
            }
        }
        .padding(.vertical, 2)
    }
}
