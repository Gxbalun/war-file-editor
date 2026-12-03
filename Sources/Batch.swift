import Foundation

struct ImportRow: Identifiable, Sendable {
    let path: String
    let sources: [URL]
    let existing: Bool
    let problem: String?
    var id: String { path }
}

extension WarSession {
    func planImport(_ urls: [URL], folder: String, changes: [String: WarChange]) throws -> [ImportRow] {
        var targets: [String: [URL]] = [:]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        func collect(_ url: URL, path: String) throws {
            let info = try url.resourceValues(forKeys: keys)
            guard info.isSymbolicLink != true else { throw WarError("请移除符号链接后导入：\(url.path)") }
            if info.isDirectory == true {
                let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))
                for child in children.sorted(by: { $0.path < $1.path }) {
                    try collect(child, path: path + "/" + child.lastPathComponent)
                }
            } else if info.isRegularFile == true {
                if targets[path]?.contains(url) != true { targets[path, default: []].append(url) }
            } else { throw WarError("无法导入此文件：\(url.path)") }
        }
        for url in urls { try collect(url, path: folder + url.lastPathComponent) }
        guard !targets.isEmpty else { throw WarError("所选项目中没有可导入的文件。") }
        return targets.keys.sorted().map { path in
            let exists = archive.byPath[path] != nil || changes[path] != nil
            do {
                let checked = try validate(path, changes: changes, adding: !exists)
                return ImportRow(path: checked, sources: targets[path]!, existing: exists, problem: nil)
            } catch { return ImportRow(path: path, sources: targets[path]!, existing: exists, problem: error.localizedDescription) }
        }
    }

    func stageImport(_ choices: [(String, URL)]) throws -> [WarChange] {
        let paths = Set(choices.map { $0.0 })
        var staged: [WarChange] = []
        do {
            for (path, url) in choices {
                var parent = EntryTree.parent(of: path)
                while let dir = parent {
                    if paths.contains(String(dir.dropLast())) { throw WarError("文件与目录同名：\(dir)；请选择跳过其中一项。") }
                    parent = EntryTree.parent(of: dir)
                }
                staged.append(try WarChange(path: path, source: url, scratch: scratch))
            }
            return staged
        } catch {
            staged.forEach { $0.removeTemporaryFile() }
            throw error
        }
    }
}
