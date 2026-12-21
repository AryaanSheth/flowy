import AppKit

@main
enum FlowyMain {
    @MainActor
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--local" {
            exit(LocalCLI.run(Array(args.dropFirst())))
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()

        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
