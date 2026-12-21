import SwiftUI

struct ExportControls: View {
    @ObservedObject var state: AppState
    @State private var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 14) {
                row("字幕", mode: $state.media.subtitles)
                if state.media.subtitles != .off {
                    HStack {
                        Text("语言").foregroundStyle(.secondary)
                        TextField("zh.*,en.*,ja", text: $state.media.languages).textFieldStyle(.roundedBorder)
                        Menu("常用") {
                            Button("中文") { state.media.languages = "zh.*" }
                            Button("中文和英文") { state.media.languages = "zh.*,en.*" }
                            Button("中文和日文") { state.media.languages = "zh.*,ja.*" }
                        }.fixedSize()
                    }
                }
                row("封面", mode: $state.media.cover)
                row("哔哩哔哩弹幕", mode: $state.media.comments, burn: true)
                Divider()
                Toggle("另存片段", isOn: $state.media.clip)
                if state.media.clip {
                    HStack {
                        TextField("开始", value: $state.media.start, format: .number).frame(width: 80)
                        Text("至")
                        TextField("结束", value: $state.media.end, format: .number).frame(width: 80)
                        Text("秒").foregroundStyle(.secondary)
                        Spacer()
                        Toggle("精确剪辑", isOn: $state.media.precise)
                    }.textFieldStyle(.roundedBorder)
                }
                if !state.media.valid { Text("请检查语言代码和片段起止时间").foregroundStyle(.orange) }
                if state.media.active {
                    HStack {
                        Text("字幕和封面以站点提供的内容为准").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("还原默认") { state.media = MediaOptions() }.buttonStyle(.link)
                    }
                }
            }.padding(.vertical, 12)
        } label: {
            Label(state.media.active ? "导出选项 · 已自定义" : "导出选项", systemImage: "slider.horizontal.3")
                .foregroundStyle(state.media.active ? Color.accentColor : .secondary)
        }
        .disabled(state.isDownloading || state.quality == .audio)
    }
    func row(_ label: String, mode: Binding<ExportMode>, burn: Bool = false) -> some View {
        HStack {
            Text(label)
            Spacer()
            Picker(label, selection: mode) {
                ForEach(ExportMode.allCases) { m in
                    Text(m == .embed && burn ? "烧录" : m.rawValue).tag(m)
                }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 258)
        }
    }
}
