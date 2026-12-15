// Checks that every Swift file imports only the package targets its own
// target declares as dependencies in Package.swift.
//
// Why: the default build system (swiftbuild) does not catch a sideways import.
// A target that imports a package target it does not declare (for example
// render-states importing ProxySwitchEngine) still builds whenever that module
// happens to be built first, so the layering in Package.swift could erode
// without any build failing. Only an import that closes a dependency cycle
// fails the build on its own.
//
// What: the target list and dependencies come from the JSON that
// "swift package dump-package" prints, so the manifest is read by SwiftPM
// itself. Each target's .swift files (its path, sources and exclude as
// declared) are scanned for import declarations, comments and string
// literals left out. An import of another package target that is not a
// direct dependency of the importing target is reported as file:line.
// Imports of system and external package modules are not checked here: the
// build reports those itself.
//
//   swift scripts/check-imports.swift [package-root]
//
// Exit codes: 0 every import is declared, 1 at least one is not (each one is
// printed), 2 the check could not run (dump-package failed, unexpected JSON,
// a target folder missing or holding no Swift files).

import Foundation

struct Setup: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

struct Target {
    let name: String
    let type: String
    let directory: String
    let sources: [String]?
    let exclude: [String]
    let dependencies: [String]
}

/// The module name SwiftPM gives a target: characters outside [A-Za-z0-9_]
/// become "_", and a leading digit gets a "_" in front.
func moduleName(_ target: String) -> String {
    var name = String(target.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") ? $0 : "_" })
    if let first = name.first, first.isNumber { name = "_" + name }
    return name
}

func dumpPackage(root: String) throws(Setup) -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["swift", "package", "dump-package", "--package-path", root]
    let output = Pipe()
    process.standardOutput = output
    do { try process.run() } catch { throw Setup("swift package dump-package did not start: \(error)") }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw Setup("swift package dump-package exited with \(process.terminationStatus)")
    }
    return data
}

func targets(from data: Data, root: String) throws(Setup) -> [Target] {
    guard let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let list = manifest["targets"] as? [[String: Any]]
    else { throw Setup("dump-package output has no targets array") }
    var result: [Target] = []
    for entry in list {
        guard let name = entry["name"] as? String, let type = entry["type"] as? String else {
            throw Setup("a target in dump-package output has no name or type")
        }
        let defaultFolder = type == "test" ? "Tests" : "Sources"
        let path = (entry["path"] as? String) ?? "\(defaultFolder)/\(name)"
        var dependencies: [String] = []
        for dependency in entry["dependencies"] as? [[String: Any]] ?? [] {
            if let byName = dependency["byName"] as? [Any], let depName = byName.first as? String {
                dependencies.append(depName)
            } else if let target = dependency["target"] as? [Any], let depName = target.first as? String {
                dependencies.append(depName)
            } else if dependency["product"] != nil {
                // A product of another package: never a target of this one.
            } else {
                throw Setup("target \(name) has a dependency of an unknown kind: \(dependency.keys.sorted())")
            }
        }
        result.append(Target(name: name, type: type, directory: (root as NSString).appendingPathComponent(path),
                             sources: entry["sources"] as? [String], exclude: entry["exclude"] as? [String] ?? [],
                             dependencies: dependencies))
    }
    return result
}

func swiftFiles(of target: Target) throws(Setup) -> [String] {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: target.directory, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw Setup("target \(target.name): folder \(target.directory) not found")
    }
    let excluded = target.exclude.map { (target.directory as NSString).appendingPathComponent($0) }
    let included = target.sources.map { $0.map { (target.directory as NSString).appendingPathComponent($0) } }
    func within(_ path: String, _ prefix: String) -> Bool { path == prefix || path.hasPrefix(prefix + "/") }
    guard let walker = FileManager.default.enumerator(atPath: target.directory) else {
        throw Setup("target \(target.name): folder \(target.directory) does not list")
    }
    var files: [String] = []
    while let relative = walker.nextObject() as? String {
        let path = (target.directory as NSString).appendingPathComponent(relative)
        if excluded.contains(where: { within(path, $0) }) { continue }
        if let included, !included.contains(where: { within(path, $0) }) { continue }
        if relative.hasSuffix(".swift") { files.append(path) }
    }
    guard !files.isEmpty else { throw Setup("target \(target.name): no Swift files under \(target.directory)") }
    return files.sorted()
}

/// Each line with comments and string literal contents blanked out, so only
/// code is left to look for imports in.
func codeLines(_ text: String) -> [String] {
    var lines: [String] = []
    var commentDepth = 0
    var inMultilineString = false
    for raw in text.components(separatedBy: "\n") {
        let chars = Array(raw)
        var code = ""
        var inString = false
        var index = 0
        func at(_ offset: Int, _ s: String) -> Bool {
            let wanted = Array(s)
            guard index + offset + wanted.count <= chars.count else { return false }
            return Array(chars[(index + offset)..<(index + offset + wanted.count)]) == wanted
        }
        while index < chars.count {
            if commentDepth > 0 {
                if at(0, "*/") { commentDepth -= 1; index += 2 }
                else if at(0, "/*") { commentDepth += 1; index += 2 }
                else { index += 1 }
                code.append(" ")
            } else if inMultilineString {
                if chars[index] == "\\" { index += 2 }
                else if at(0, "\"\"\"") { inMultilineString = false; index += 3 }
                else { index += 1 }
                code.append(" ")
            } else if inString {
                if chars[index] == "\\" { index += 2 }
                else if chars[index] == "\"" { inString = false; index += 1 }
                else { index += 1 }
                code.append(" ")
            } else if at(0, "//") {
                break
            } else if at(0, "/*") {
                commentDepth = 1; index += 2; code.append(" ")
            } else if at(0, "\"\"\"") {
                inMultilineString = true; index += 3; code.append(" ")
            } else if chars[index] == "\"" {
                inString = true; index += 1; code.append(" ")
            } else {
                code.append(chars[index]); index += 1
            }
        }
        lines.append(code)
    }
    return lines
}

let modifiers: Set<String> = ["public", "package", "internal", "fileprivate", "private"]
let importKinds: Set<String> = ["typealias", "struct", "class", "enum", "protocol", "let", "var", "func"]

/// The top-level module of an import declaration on this line, or nil when
/// the line holds none: "@testable import A", "public import A",
/// "import struct A.B" all give "A".
func importedModule(_ line: String) -> String? {
    var tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == ";" }).map(String.init)[...]
    while let first = tokens.first, first.hasPrefix("@") || modifiers.contains(first) { tokens = tokens.dropFirst() }
    guard tokens.first == "import" else { return nil }
    tokens = tokens.dropFirst()
    if let first = tokens.first, importKinds.contains(first) { tokens = tokens.dropFirst() }
    guard let path = tokens.first, let module = path.split(separator: ".").first else { return nil }
    return String(module)
}

func run() throws(Setup) -> Int32 {
    let scriptDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let root = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : scriptDirectory.deletingLastPathComponent().path
    let all = try targets(from: try dumpPackage(root: root), root: root)
    let names = Set(all.map(\.name))
    let byModule = Dictionary(all.map { (moduleName($0.name), $0.name) }, uniquingKeysWith: { first, _ in first })
    let scanned: Set<String> = ["regular", "executable", "test", "macro"]
    let unscanned: Set<String> = ["system", "binary", "plugin"]
    var misses: [String] = []
    var fileCount = 0
    for target in all {
        if unscanned.contains(target.type) { continue }
        guard scanned.contains(target.type) else { throw Setup("target \(target.name) has an unknown type \(target.type)") }
        let declared = Set(target.dependencies.filter(names.contains))
        for path in try swiftFiles(of: target) {
            fileCount += 1
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw Setup("\(path) does not read as UTF-8") }
            for (offset, line) in codeLines(text).enumerated() {
                guard let module = importedModule(line), let imported = byModule[module], imported != target.name,
                      !declared.contains(imported) else { continue }
                misses.append("\(path):\(offset + 1): target \(target.name) imports \(imported), which it does not declare as a dependency")
            }
        }
    }
    for miss in misses { print(miss) }
    if misses.isEmpty {
        print("check-imports: \(fileCount) files in \(all.count) targets import only declared package targets")
        return 0
    }
    print("check-imports: \(misses.count) undeclared package-target import(s)")
    return 1
}

do {
    exit(try run())
} catch {
    FileHandle.standardError.write(Data("check-imports: \(error.message)\n".utf8))
    exit(2)
}
