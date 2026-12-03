import SwiftUI

final class BatchRequest: ObservableObject, Identifiable {
    let id = UUID()
    let rows: [ImportRow]
    @Published var choices: [String: Int]
    init(_ rows: [ImportRow]) {
        self.rows = rows
        choices = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0.problem == nil && !$0.existing && $0.sources.count == 1 ? 0 : -1) })
    }
    var files: [(String, URL)] {
        rows.compactMap { row in
            guard row.problem == nil, let index = choices[row.path], row.sources.indices.contains(index) else { return nil }
            return (row.path, row.sources[index])
        }
    }
}

struct BatchView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var request: BatchRequest
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("批量导入").font(.title2.bold())
            Text("同名文件默认跳过。选择替换后，会沿用所列包内路径。").foregroundStyle(.secondary)
            List(request.rows) { row in
                HStack {
                    VStack(alignment: .leading) {
                        Text(row.path).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        if let problem = row.problem { Text(problem).font(.caption).foregroundStyle(.red) }
                    }
                    Spacer()
                    Picker("处理方式", selection: Binding(get: { request.choices[row.path] ?? -1 }, set: { request.choices[row.path] = $0 })) {
                        Text("跳过").tag(-1)
                        ForEach(row.sources.indices, id: \.self) { i in
                            Text(row.sources.count > 1 ? row.sources[i].path : (row.existing ? "替换" : "添加")).tag(i)
                        }
                    }.labelsHidden().disabled(row.problem != nil)
                }.padding(.vertical, 3)
            }
            HStack {
                Button("替换所有同名文件") {
                    for row in request.rows where row.existing && row.problem == nil && row.sources.count == 1 {
                        request.choices[row.path] = 0
                    }
                }.disabled(!request.rows.contains { $0.existing && $0.problem == nil && $0.sources.count == 1 })
                Spacer()
                Button("取消") { model.batchRequest = nil }.keyboardShortcut(.cancelAction)
                Button("导入 \(request.files.count) 项") { model.commitImport(request) }
                    .disabled(request.files.isEmpty).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 690, height: 420)
    }
}

final class ReviewRequest: ObservableObject, Identifiable {
    let id = UUID()
    @Published var path: String?
    @Published var keepName = false
    @Published var comparison = ""
    init(path: String?) { self.path = path }
}

struct ReviewView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var request: ReviewRequest
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("保存前检查 · \(model.changes.count) 项").font(.title2.bold())
            List(selection: $request.path) {
                ForEach(model.changes.keys.sorted(), id: \.self) { path in
                    if let change = model.changes[path] {
                        HStack {
                            Text(kind(change)).foregroundStyle(.secondary)
                            Text(path).lineLimit(2).help(path)
                            Spacer()
                            Text((model.session?.archive.byPath[path]?.methodLabel).map { $0 + " → Stored" } ?? "Stored")
                                .font(.system(.caption, design: .monospaced))
                            Button("撤销") { model.undoChange(path) }.buttonStyle(.borderless)
                        }.tag(path)
                    }
                }
            }.frame(minHeight: 110)
            if let path = request.path, let change = model.changes[path] {
                Text(path).font(.headline).textSelection(.enabled)
                ScrollView([.horizontal, .vertical]) {
                    Text(request.comparison).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
                .task(id: path) {
                    guard let session = model.session else { return }
                    request.comparison = "正在读取差异…"
                    let comparison = await Task.detached {
                        do { return try session.comparison(for: change) }
                        catch {
                            let old = session.archive.byPath[path].map { String($0.size) + " 字节" } ?? "新增"
                            return "原条目　" + old + "\n待保存　" + String(change.size) + " 字节\n" + error.localizedDescription
                        }
                    }.value
                    if !Task.isCancelled && request.path == path { request.comparison = comparison }
                }
            }
            HStack {
                Toggle("保留原文件名", isOn: $request.keepName)
                Spacer()
                Button("返回编辑") { model.review = nil }.keyboardShortcut(.cancelAction)
                Button("选择保存位置…") { model.saveReviewed(keepName: request.keepName) }
                    .keyboardShortcut(.defaultAction).disabled(model.changes.isEmpty)
            }
        }.padding(20).frame(width: 745, height: 510)
    }

    private func kind(_ change: WarChange) -> String {
        if model.session?.archive.byPath[change.path] == nil { return "新增" }
        switch change.content { case .file: return "替换"; case .text: return "编辑" }
    }
}
