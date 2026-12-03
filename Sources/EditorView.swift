import SwiftUI

struct EditorView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if model.session == nil {
                welcome
            } else {
                HSplitView {
                    browser.frame(minWidth: 510)
                    inspector.frame(minWidth: 240, idealWidth: 265, maxWidth: 320)
                }
            }
            Divider()
            statusBar
        }
        .frame(minWidth: 810, minHeight: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $model.addRequest) { request in AddFileSheet(model: model, request: request) }
        .sheet(item: $model.batchRequest) { BatchView(model: model, request: $0) }
        .sheet(item: $model.review) { ReviewView(model: model, request: $0) }
        .alert(item: $model.alert) { alert in
            Alert(title: Text("操作未完成"), message: Text(alert.message), dismissButton: .default(Text("好")))
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: "archivebox.fill")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.session?.userURL.lastPathComponent ?? "WAR 文件编辑器")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let url = model.session?.userURL {
                    Text(url.deletingLastPathComponent().path)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer(minLength: 8)
            Button(action: model.chooseArchive) { Label("打开…", systemImage: "folder") }
                .disabled(!model.isInteractive)
            Button(action: model.chooseNewFile) { Label("添加文件…", systemImage: "plus") }
                .disabled(model.session == nil || !model.isInteractive)
            Button(action: model.chooseSaveLocation) { Label("保存 WAR…", systemImage: "arrow.down.to.line") }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canSave)
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 10)
        .controlSize(.large)
    }

    private var welcome: some View {
        VStack(spacing: 13) {
            Image(systemName: "archivebox")
                .font(.system(size: 35, weight: .regular))
                .foregroundStyle(Color.accentColor)
                .frame(width: 68, height: 68)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 19))
                .accessibilityHidden(true)
            Text("打开一个 WAR 文件").font(.title2.weight(.semibold))
            Text("添加、替换文件，或直接编辑包内文本。")
                .foregroundStyle(.secondary)
            Button("选择 WAR…", action: model.chooseArchive)
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!model.isInteractive)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .dropDestination(for: URL.self) { urls, _ in
            guard model.isInteractive, let url = urls.first, url.pathExtension.lowercased() == "war" else { return false }
            model.open(url)
            return true
        }
    }

    private var browser: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("搜索文件名或包内路径", text: Binding(get: { model.query }, set: model.setQuery))
                    .textFieldStyle(.plain)
                    .accessibilityLabel("搜索文件名或包内路径")
                if !model.query.isEmpty {
                    Button(action: { model.setQuery("") }) {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain).accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .padding(11)
            .disabled(!model.isInteractive)
            Divider()
            EntryOutlineView(model: model)
                .id(model.browserID)
            .overlay {
                if model.visibleEntries.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: !model.visibleEntries.isSearching ? "doc" : "magnifyingglass")
                            .font(.system(size: 20))
                        Text(!model.visibleEntries.isSearching ? "包内暂无文件" : "没有符合条件的文件")
                    }
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
                }
            }

        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                if let row = model.selection {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: row.isDirectory ? "folder.fill" : (row.name.lowercased().hasSuffix(".jar") ? "shippingbox.fill" : "doc.fill"))
                            .font(.system(size: 24)).foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                        Text(row.name).font(.headline).textSelection(.enabled)
                        Text(row.path).font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Divider()
                    if row.isDirectory {
                        Button(action: model.chooseNewFile) { Label("添加到此文件夹…", systemImage: "plus") }
                            .controlSize(.large).disabled(!model.isInteractive)
                    } else {
                        LabeledContent("大小", value: row.sizeLabel)
                        LabeledContent("压缩方式", value: row.method == "Stored" ? "Stored · 不压缩" : row.method)
                        if let change = row.change { LabeledContent("状态", value: change.rawValue + "，待保存") }
                        Divider()
                        VStack(alignment: .leading, spacing: 9) {
                            Button(action: model.exportSelected) { Label("导出所选文件…", systemImage: "square.and.arrow.up") }
                                .disabled(!row.isRegular || !model.isInteractive)
                            Button(action: model.editSelected) { Label("编辑文本…", systemImage: "pencil") }
                                .disabled(!row.isRegular || !model.isInteractive || row.size > WarArchive.textLimit)
                            Button(action: model.chooseReplacement) { Label("替换文件…", systemImage: "arrow.triangle.2.circlepath") }
                                .disabled(!row.isRegular || !model.isInteractive)
                            if row.change != nil {
                                Button(action: model.undoSelected) { Label("撤销这项修改", systemImage: "arrow.uturn.backward") }
                                    .disabled(!model.isInteractive)
                            }
                        }
                        .controlSize(.large)
                    }
                } else {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 24)).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text("选择包内文件或文件夹").font(.headline)
                    Text("展开文件夹浏览，选中文件后可以编辑或替换。")
                        .foregroundStyle(.secondary)
                }
                if model.session?.archive.hasJarSignatures == true {
                    Divider()
                    Label("检测到签名文件。修改已签名的内容可能导致签名校验失败。", systemImage: "signature")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if let activity = model.activity {
                ProgressView().controlSize(.small).scaleEffect(0.75).frame(width: 15, height: 15)
                Text(activity)
            } else if let notice = model.exportNotice {
                Text(notice)
            } else if let notice = model.savedNotice {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                Text(notice).lineLimit(1).truncationMode(.middle)
                Button("在 Finder 中显示", action: model.revealSavedArchive).buttonStyle(.link)
            } else if model.session != nil {
                Text("\(model.visibleEntries.tree.fileCount) 个文件")
                if !model.changes.isEmpty {
                    Text("·  \(model.changes.count) 项待保存").foregroundStyle(Color.accentColor)
                }
            } else {
                Text("可将 .war 文件拖到此窗口")
            }
            Spacer()
            if model.session != nil {
                Label("写入方式：Stored", systemImage: "tray.and.arrow.down")
                    .fixedSize().help("新增或修改的文件以不压缩的方式写入")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 13)
        .frame(height: 31)
    }


}

private struct AddFileSheet: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var request: AddRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("添加文件").font(.title2.weight(.semibold))
            Label(request.source.lastPathComponent, systemImage: "doc").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                Text("包内完整路径").font(.subheadline.weight(.medium))
                TextField("例如 WEB-INF/lib/example.jar", text: $request.path)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onChange(of: request.path) { _ in request.error = nil }
                Text("路径包含文件名。使用 / 分隔目录。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = request.error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { model.addRequest = nil }.keyboardShortcut(.cancelAction)
                Button("添加") { request.error = model.addFile(request, path: request.path) }
                    .keyboardShortcut(.defaultAction).disabled(request.path.isEmpty)
            }
        }
        .padding(22).frame(width: 480)
    }
}

struct EditTextView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var request: TextRequest

    @ObservedObject var search: DocumentSearch

    init(model: EditorModel, request: TextRequest) {
        self.model = model
        self.request = request
        self.search = request.search
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(request.path)
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(request.path).textSelection(.enabled)
                Spacer()
                Button("查找与替换…") { request.find(.showReplaceInterface) }
            }
            if search.visible { DocumentSearchBar(search: search) }
            NumberedTextEditor(request: request)
            if let error = request.error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack(spacing: 10) {
                Picker("保存编码", selection: $request.encoding) {
                    ForEach(WarTextEncoding.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                Picker("换行", selection: $request.ending) {
                    ForEach(WarLineEnding.allCases.filter { $0 != .mixed || request.document.lineEnding == .mixed }, id: \.self) {
                        Text($0.label).tag($0)
                    }
                }.fixedSize()
                Spacer()
                Button("取消", action: model.cancelText)
                    .keyboardShortcut(search.visible ? nil : .cancelAction)
                Button("应用修改", action: model.applyCurrentText)
                    .buttonStyle(.borderedProminent)
                    .disabled(!request.hasChanges)
                    .help("应用到待保存的 WAR（⌘S）")
            }
        }
        .padding(20).frame(minWidth: 680, maxWidth: .infinity, minHeight: 330, maxHeight: .infinity)
    }
}
