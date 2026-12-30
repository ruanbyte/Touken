import Foundation

/// One transient selection. File numbers stay stable when a file is excluded.
/// Validate transaction IDs and refunds only after assembling the active files.
public struct StatementBatch:Sendable {
    public enum Format:String, Sendable { case csv, json }
    public struct Location:Sendable,Equatable {
        /// CSV line including its header, or one-based JSON item.
        /// Zero identifies an invalid JSON document outside any item.
        public let file,line:Int
        public let format:Format
        init(file:Int,line:Int,format:Format = .csv) {
            self.file = file
            self.line = line
            self.format = format
        }
    }
    public struct Mapping:Sendable {
        public let key:String
        public let column:Int?
        public let value:String
    }
    public struct Duplicate:Sendable {
        public let first,repeated:Location
    }
    public enum Issue:Error,Equatable {
        case selection, tooLarge, unreadable(Int), invalid(Location), conflict(Location), workspaceSpelling(Location)
    }
    public struct Combined:Sendable {
        public let statement:StatementCSV
        public let duplicates:[Duplicate]
        fileprivate let origins:[Location]

        public func location(line:Int) -> Location? {
            guard line >= 2, line-2 < origins.count else { return nil }
            return origins[line-2]
        }

        public func budget(now:Date,zone:TimeZone) throws -> MonthlyBudget {
            do { return try MonthlyBudget(statement,now:now,zone:zone) }
            catch let error as StatementCSV.Issue { throw translate(error,origins:origins) }
        }
    }

    private let parts:[[Substring]]
    public let formats:[Format]
    private let columns:[[Int]]

    /// The preview uses the same frozen data as verification and undo.
    public func mapping(file:Int,entry:Int = 1) -> [Mapping] {
        guard file > 0, file <= parts.count, entry > 0, entry <= parts[file-1].count else { return [] }
        let values = parts[file-1][entry-1].split(separator:",",maxSplits:11,omittingEmptySubsequences:false)
        let keys = StatementCSV.header.split(separator:",")
        guard values.count == keys.count else { return [] }
        return keys.indices.map { index in
            let column = formats[file-1] == .csv ? columns[file-1][index]+1 : nil
            return Mapping(key:String(keys[index]),column:column,value:String(values[index]))
        }
    }
    public var counts:[Int] { parts.map(\.count) }
    private static let maxFiles = 16

    public static func read(_ urls:[URL]) throws -> Self {
        guard (1...maxFiles).contains(urls.count) else { throw Issue.selection }
        var remaining = StatementCSV.byteLimit
        var files:[Data] = []
        var formats:[Format] = []
        for url in urls {
            try Task.checkCancellation()
            do {
                guard let format = Format(rawValue:url.pathExtension.lowercased()) else { throw LocalError.invalid }
                let data = try SelectedFile.read(url,extension:format.rawValue,limit:remaining)
                formats.append(format)
                remaining -= data.count
                files.append(data)
            } catch LocalError.tooLarge { throw Issue.tooLarge }
            catch is CancellationError { throw CancellationError() }
            catch { throw Issue.unreadable(files.count+1) }
        }
        return try Self(files:files,formats:formats)
    }

    public init(files:[Data],formats:[Format]? = nil) throws {
        guard (1...Self.maxFiles).contains(files.count) else { throw Issue.selection }
        let types = formats ?? Array(repeating:.csv,count:files.count)
        guard types.count == files.count else { throw Issue.selection }
        self.formats = types
        var positions = [[Int]]()
        var bytes = StatementCSV.byteLimit, rows = StatementCSV.rowLimit
        var inputs:[[Substring]] = []
        for data in files {
            try Task.checkCancellation()
            guard data.count <= bytes else { throw Issue.tooLarge }
            bytes -= data.count
            let file = inputs.count+1
            let entries:[Substring]
            switch types[file-1] {
            case .csv:
                do {
                    let table = try StatementCSV.table(data)
                    positions.append(table.columns)
                    entries = Array(table.lines.dropFirst())
                } catch StatementCSV.Issue.invalid(let line) { throw Issue.invalid(.init(file:file,line:line)) }
                  catch StatementCSV.Issue.tooLarge { throw Issue.tooLarge }
            case .json:
                entries = try StatementJSON.rows(data,file:file)
                positions.append([])
            }
            guard entries.count <= rows else { throw Issue.tooLarge }
            rows -= entries.count
            inputs.append(entries)
        }
        columns = positions
        parts = inputs
    }

    public func combine(omitting:Set<Int> = []) throws -> Combined {
        guard omitting.count < parts.count, omitting.allSatisfy({ (1...parts.count).contains($0) })
        else { throw Issue.selection }
        var lines = [Substring(StatementCSV.header)]
        var origins:[Location] = []
        for (i,rows) in parts.enumerated() where !omitting.contains(i+1) {
            try Task.checkCancellation()
            for (j,row) in rows.enumerated() {
                lines.append(row)
                origins.append(.init(file:i+1,line:j+(formats[i] == .csv ? 2 : 1),format:formats[i]))
            }
        }
        let statement:StatementCSV
        do { statement = try StatementCSV(lines:lines) }
        catch let issue as StatementCSV.Issue { throw translate(issue,origins:origins) }
        if let line = statement.workspaceConflictLine { throw Issue.workspaceSpelling(origins[line-2]) }
        let duplicates = statement.repeatedLines.map { Duplicate(first:origins[$0.first-2],repeated:origins[$0.repeated-2]) }
        return Combined(statement:statement,duplicates:duplicates,origins:origins)
    }
}

private func translate(_ issue:StatementCSV.Issue,origins:[StatementBatch.Location]) -> StatementBatch.Issue {
    switch issue {
    case .invalid(let line): return .invalid(origins[line-2])
    case .conflict(let line): return .conflict(origins[line-2])
    case .workspaceSpelling(let line): return .workspaceSpelling(origins[line-2])
    case .tooLarge: return .tooLarge
    }
}
