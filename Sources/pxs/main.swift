import Darwin
import Foundation
import ProxySwitchAdapters
import ProxySwitchApplication
import ProxySwitchCLI
import ProxySwitchEngine

let arguments = Array(CommandLine.arguments.dropFirst())
if let first = arguments.first, first == "engine" || first == "ca" {
    exit(PXSMain.run(arguments) { recordPath, pacURL in
        _ = ControlHost.restoreAfterOwnerGone(recordPath: recordPath, pacURL: pacURL)
    })
}
exit(PXSCLI.runBlocking(arguments, variables: ProcessInfo.processInfo.environment))
