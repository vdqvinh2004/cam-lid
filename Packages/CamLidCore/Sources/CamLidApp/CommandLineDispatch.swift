import Foundation
import CamLidCLI

/// The release ships `Contents/Helpers/camlid` as a link to the app's own executable instead of a second copy of the same
/// code (2.8 MB). Started under the name `camlid`, the executable is the command; under its own name `CamLid`, the app.
public enum CommandLineDispatch {
    public static func isToolName(_ argv0: String?) -> Bool {
        argv0.map { URL(fileURLWithPath: $0).lastPathComponent == "camlid" } ?? false
    }

    public static func runToolIfNamed(_ argv0: String? = CommandLine.arguments.first) {
        if isToolName(argv0) { CommandLineTool.run() }
    }
}
