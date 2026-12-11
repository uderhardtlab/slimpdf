import Foundation
import SlimCore

let arguments = Array(CommandLine.arguments.dropFirst())
guard let tools = try? Tools.locate() else {
    print("Slim's built-in tools were not found.")
    exit(1)
}
exit(SlimCLI.run(arguments, tools: tools))
