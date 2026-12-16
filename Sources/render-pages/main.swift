import Foundation
import ProxySwitchCore
import ProxySwitchEngine

// Writes every page the engine draws as an .html file, from made-up values,
// for design review: open them in a browser and switch the system between
// light and dark. Never bundled (scripts/bundle.sh builds only the app and pxs).
//
//   swift run render-pages <folder> [--language ko|en]
//
// Exit codes: 0 written, 1 a file could not be written, 2 bad arguments.

var arguments = Array(CommandLine.arguments.dropFirst())
var language = Language.system
if let flag = arguments.firstIndex(of: "--language") {
    guard flag + 1 < arguments.count, let picked = Language(rawValue: arguments[flag + 1]) else {
        FileHandle.standardError.write(Data("usage: render-pages <folder> [--language ko|en]\n".utf8))
        exit(2)
    }
    language = picked
    arguments.removeSubrange(flag...(flag + 1))
}
guard arguments.count == 1 else {
    FileHandle.standardError.write(Data("usage: render-pages <folder> [--language ko|en]\n".utf8))
    exit(2)
}
let folder = URL(fileURLWithPath: arguments[0], isDirectory: true)
let samples = Language.$current.withValue(language) { PageCatalog.samples() }
do {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for sample in samples {
        let file = folder.appendingPathComponent(sample.name + ".html")
        try Data(sample.html.utf8).write(to: file)
        print("\(file.path)\t\(sample.html.utf8.count) bytes")
    }
} catch {
    FileHandle.standardError.write(Data("render-pages: \(error)\n".utf8))
    exit(1)
}
