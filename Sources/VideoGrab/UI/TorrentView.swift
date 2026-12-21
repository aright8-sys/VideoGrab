import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

enum TorrentLink {
    static func normalize(_ text: String) -> String? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.range(of: #"^[a-fA-F0-9]{40}$"#, options: .regularExpression) != nil {
            return "magnet:?xt=urn:btih:" + raw.lowercased()
        }
        if raw.lowercased().hasPrefix("thunder://"),
            let bytes = Data(base64Encoded: String(raw.dropFirst(10))),
            let decoded = String(data: bytes, encoding: .utf8),
            decoded.hasPrefix("AA"), decoded.hasSuffix("ZZ")
        {
            let item = String(decoded.dropFirst(2).dropLast(2))
            if item.lowercased().hasPrefix("thunder:") { return nil }
            return item.hasPrefix("https://") || item.hasPrefix("http://") ? item : normalize(item)
        }
        if raw.lowercased().hasPrefix("magnet:?"), raw.lowercased().contains("xt=urn:bt") {
            return "magnet:?" + raw.dropFirst(8)
        }
        if raw.hasPrefix("/"), raw.lowercased().hasSuffix(".torrent") { return raw }
        return nil
    }
    static func fingerprint(_ source: String) -> String? {
        guard source.hasPrefix("/") else { return nil }
        guard let size = try? FileManager.default.attributesOfItem(atPath: source)[.size] as? NSNumber,
            size.intValue < 32 * 1024 * 1024, let bytes = try? Data(contentsOf: URL(fileURLWithPath: source))
        else { return nil }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

struct TorrentItem: Identifiable {
    var name: String
    var id: String
    var ids: Set<Int>
    var size: Int64
    var children: [TorrentItem]?
    static func tree(_ files: [EngineFile], prefix: String = "") -> [Self] {
        let groups = Dictionary(grouping: files) { String($0.Path.dropFirst(prefix.count).prefix { $0 != "/" }) }
        return groups.keys.sorted().map { name in
            let rows = groups[name]!
            let path = prefix + name
            let branch = rows.first!.Path != path
            return Self(
                name: name, id: path, ids: Set(rows.map(\.Index)), size: rows.reduce(0) { $0 + $1.Size },
                children: branch ? tree(rows, prefix: path + "/") : nil)
        }
    }
}

struct TorrentView: View {
    @ObservedObject var state: AppState
    @ObservedObject var router: MainWindowRouter
    @State private var engine = EngineClient()
    @State private var input = ""
    @State private var files: [EngineFile] = []
    @State private var tree: [TorrentItem] = []
    @State private var selection: Set<Int> = []
    @State private var loading = false
    @State private var message = ""
    @State private var fingerprint: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("磁力与种子").font(.title2.weight(.semibold))
            HStack {
                TextField("粘贴磁力链接、40 位哈希或迅雷链接", text: $input).textFieldStyle(.plain)
                    .onSubmit { preview() }
                Button {
                    choose()
                } label: {
                    Image(systemName: "folder")
                }.buttonStyle(.plain).help("打开种子文件")
                Button(loading ? "取消" : "读取文件") {
                    if loading { cancel() } else { preview() }
                }.buttonStyle(.borderedProminent).disabled(input.isEmpty)
            }.padding(12).background(.background, in: RoundedRectangle(cornerRadius: 12))
                .onChange(of: input) { _, _ in
                    cancel()
                    files = []
                    tree = []
                    selection = []
                    message = ""
                }
            if files.isEmpty {
                VStack(spacing: 14) {
                    if loading {
                        ProgressView()
                    } else {
                        Image(systemName: "point.3.connected.trianglepath.dotted").font(
                            .system(size: 38, weight: .light)
                        ).foregroundStyle(.secondary)
                    }
                    Text(loading ? "正在读取文件列表，最多等待三分钟" : message.isEmpty ? "将 .torrent 文件拖到这里" : message)
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if !loading { Button("选择种子文件…") { choose() } }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(tree, children: \.children) { row in
                    HStack {
                        let all = row.ids.isSubset(of: selection)
                        Button {
                            if all { selection.subtract(row.ids) } else { selection.formUnion(row.ids) }
                        } label: {
                            Image(
                                systemName: all
                                    ? "checkmark.square.fill"
                                    : row.ids.isDisjoint(with: selection) ? "square" : "minus.square.fill"
                            )
                            .foregroundStyle(all ? Color.accentColor : .secondary)
                        }.buttonStyle(.plain)
                        Label(row.name, systemImage: row.children == nil ? "doc" : "folder").lineLimit(1)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: row.size, countStyle: .file)).foregroundStyle(
                            .secondary)
                    }
                }.listStyle(.inset).clipShape(RoundedRectangle(cornerRadius: 10))
                HStack {
                    Button(selection.count == files.count ? "全不选" : "全选") {
                        selection = selection.count == files.count ? [] : Set(files.map(\.Index))
                    }
                    Text("已选 \(selection.count) / \(files.count)").foregroundStyle(.secondary)
                    Spacer()
                    Button("下载所选文件") {
                        guard let source = TorrentLink.normalize(input),
                            fingerprint == TorrentLink.fingerprint(source)
                        else {
                            message = "种子已变化，请重新读取"
                            files = []
                            return
                        }
                        let title = tree.first?.name ?? "BT"
                        state.startTorrent(
                            source, selection: selection.sorted(), title: title, fingerprint: fingerprint)
                        router.selectedTab = .downloads
                    }.buttonStyle(.borderedProminent).disabled(
                        selection.isEmpty || state.isDownloading || state.isUpdatingApp)
                }
            }
            HStack {
                Button {
                    state.chooseSaveDir()
                } label: {
                    Label(state.saveDir.lastPathComponent, systemImage: "folder")
                }.disabled(state.isDownloading)
                Spacer()
                Text("BT 直连 · 不上传文件 · 私有资源请使用种子文件").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear {
            if let incoming = state.torrentInput {
                input = incoming
                state.torrentInput = nil
            }
        }
        .onDisappear { cancel() }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL, url.pathExtension.lowercased() == "torrent" else {
                return false
            }
            input = url.path
            return true
        }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]
        if panel.runModal() == .OK, let url = panel.url { input = url.path }
    }
    private func cancel() {
        engine.cancel()
        loading = false
    }
    private func preview() {
        guard !loading, let source = TorrentLink.normalize(input) else {
            message = "无法识别，请检查链接。"
            return
        }
        if source.hasPrefix("http") {
            state.replaceURLText(source)
            router.selectedTab = .downloads
            return
        }
        files = []
        tree = []
        selection = []
        loading = true
        fingerprint = TorrentLink.fingerprint(source)
        let request = EngineRequest(Method: "torrent.list", URL: source, Destination: state.saveDir.path)
        engine.start(
            request, retries: 0,
            files: { list in
                files = list
                tree = TorrentItem.tree(list)
                selection = Set(list.map(\.Index))
            }, progress: { _, _ in },
            finish: { result in
                loading = false
                if case .failure(let reason) = result { message = reason }
            })
    }
}
