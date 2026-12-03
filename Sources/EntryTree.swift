import Foundation
import UniformTypeIdentifiers

struct EntryRow: Identifiable {
    let path: String
    let size: UInt64
    let method: String
    let isRegular: Bool
    let change: ChangeKind?

    var id: String { path }
    var isDirectory: Bool { path.hasSuffix("/") }
    var name: String {
        let basename = (path as NSString).lastPathComponent
        return basename.isEmpty ? path : basename
    }
    var opensAsText: Bool {
        guard isRegular else { return false }
        let filename = name.lowercased()
        if ["readme", "license", "dockerfile", "makefile", ".env", ".gitignore", ".gitattributes",
            ".editorconfig", "manifest.mf"].contains(filename) || filename.hasPrefix(".env.") { return true }
        let ext = (filename as NSString).pathExtension
        if ["txt", "yml", "yaml", "properties", "conf", "config", "ini", "cfg", "toml", "json", "xml", "xsd",
            "xslt", "dtd", "mf", "jsp", "jspx", "jspf", "tld", "tag", "tagx", "ftl", "vm", "java", "sql",
            "sh", "bat", "cmd", "md", "log", "csv", "html", "htm", "css", "js", "ts", "svg", "gradle"].contains(ext) { return true }
        return UTType(filenameExtension: ext)?.conforms(to: .text) == true
    }
    var sizeLabel: String { ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file) }

    enum ChangeKind: String {
        case added = "新增"
        case updated = "已修改"
    }

    static func directory(_ path: String) -> EntryRow {
        EntryRow(path: path, size: 0, method: "", isRegular: false, change: nil)
    }
}

final class EntryTree {
    let byPath: [String: EntryRow]
    let children: [String: [String]]
    let fileCount: Int

    init(rows: [EntryRow] = []) {
        var entries = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0) })
        for row in rows {
            var parent = Self.parent(of: row.path)
            while let path = parent, entries[path] == nil {
                entries[path] = .directory(path)
                parent = Self.parent(of: path)
            }
        }
        var grouped: [String: [EntryRow]] = [:]
        for row in entries.values {
            grouped[Self.parent(of: row.path) ?? "", default: []].append(row)
        }
        byPath = entries
        children = grouped.mapValues { siblings in
            siblings.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.path.utf8.lexicographicallyPrecedes(rhs.path.utf8) : order == .orderedAscending
            }.map(\.path)
        }
        fileCount = rows.filter { !$0.isDirectory }.count
    }

    static func parent(of path: String) -> String? {
        let name = path.hasSuffix("/") ? path.dropLast() : path[...]
        guard let slash = name.lastIndex(of: "/") else { return nil }
        return String(name[...slash])
    }

    func visible(matching search: String) -> VisibleEntries {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else {
            return VisibleEntries(tree: self, children: children, paths: Set(byPath.keys), isSearching: false)
        }
        var matches: Set<String> = []
        for row in byPath.values where row.path.localizedCaseInsensitiveContains(needle) {
            var current: String? = row.path
            while let path = current, matches.insert(path).inserted {
                current = Self.parent(of: path)
            }
        }
        var visibleChildren: [String: [String]] = [:]
        for (parent, paths) in children where parent.isEmpty || matches.contains(parent) {
            visibleChildren[parent] = paths.filter { matches.contains($0) }
        }
        return VisibleEntries(tree: self, children: visibleChildren, paths: matches, isSearching: true)
    }
}

final class VisibleEntries {
    let tree: EntryTree
    let children: [String: [String]]
    let paths: Set<String>
    let isSearching: Bool
    var isEmpty: Bool { children[""]?.isEmpty ?? true }

    init(tree: EntryTree, children: [String: [String]], paths: Set<String>, isSearching: Bool) {
        self.tree = tree
        self.children = children
        self.paths = paths
        self.isSearching = isSearching
    }
}
