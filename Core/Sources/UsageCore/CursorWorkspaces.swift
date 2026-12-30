// Adapted from CodeBurn src/providers/cursor.ts loadWorkspaceMap.
// Copyright (c) 2026 AgentSeal, MIT. No implicit sibling discovery or persistent paths.
import Foundation

struct CursorWorkspaces {
    private var paths:[String:String] = [:]
    private var disputed = Set<String>()

    func folder(for session:String) -> String? {
        disputed.contains(session) ? nil : paths[session]
    }

    static func read(_ root:URL) throws -> Self {
        guard root.isFileURL, root.lastPathComponent == "workspaceStorage",
              !root.pathComponents.contains("..") else { throw DatabaseImportError.wrongSource }
        let scoped = root.startAccessingSecurityScopedResource()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }
        let identity = try FolderIdentity.read(root)
        let files = try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
        guard files.count <= 1024 else { throw DatabaseImportError.limit }
        var result = Self(), remaining = 128 * 1024 * 1024
        for directory in files {
            try Task.checkCancellation()
            guard let before = try? FolderIdentity.read(directory) else { continue }
            do {
                // Read only these two files, never follow the URI to a project.
                let data = try SelectedFile.read(directory.appendingPathComponent("workspace.json"),extension:"json",limit:65536)
                guard let object = try JSONSerialization.jsonObject(with:data) as? ImportObject,
                      let uri = object.field("folder"), uri.hasPrefix("file:///"),
                      let components = URLComponents(string:uri), components.query == nil, components.fragment == nil,
                      components.path.hasPrefix("/"), components.path.utf8.count <= 4096,
                      !components.path.contains("\0"), !components.path.split(separator:"/").contains("..") else { continue }
                let db = try CursorSnapshot.read(directory,remaining:&remaining)
                let ids = try Importer.cursorComposers(db)
                guard try FolderIdentity.read(directory) == before else { throw LocalError.notPermitted }
                for id in ids {
                    if let old = result.paths[id], !old.utf8.elementsEqual(components.path.utf8) {
                        result.disputed.insert(id)
                    } else {
                        result.paths[id] = components.path
                    }
                    guard result.paths.count <= 100_000 else { throw DatabaseImportError.limit }
                }
            } catch is CancellationError { throw CancellationError() }
            catch DatabaseImportError.limit { throw DatabaseImportError.limit }
            catch { continue } // Unreadable, active or non-project workspace.
        }
        guard try FolderIdentity.read(root) == identity else { throw LocalError.notPermitted }
        return result
    }
}
