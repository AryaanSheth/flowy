import Foundation

enum LocalCLI {
    private static let usage = """
    Usage: Flowy --local [--state-dir /absolute/directory] <command>
      status                       Show local storage status, not live recording status
      history search <query>       Print matching entry IDs without transcript text
      history export <id>          Write one saved transcript to stdout
      config export </path>        Write saved settings to a new private file
      config validate </path>      Validate a settings backup without applying it

    This command does not launch the app or control recording.
    """

    private enum Invalid: Error { case usage }

    static func run(_ arguments: [String]) -> Int32 {
        var args = ArraySlice(arguments)
        do {
            let directory: URL
            if args.first == "--state-dir" {
                guard let path = args.dropFirst().first else { throw Invalid.usage }
                directory = try absoluteURL(path)
                args = args.dropFirst(2)
            } else {
                directory = AppConfig.configURL.deletingLastPathComponent()
            }
            let history = TranscriptHistory(directory: directory)
            let configURL = directory.appendingPathComponent("config.json")

            switch Array(args) {
            case ["help"], ["--help"]:
                print(usage)
            case ["status"]:
                let count = try history.load().count
                let config = FileManager.default.fileExists(atPath: configURL.path)
                    ? try ConfigBackup.read(from: configURL) : AppConfig()
                print("History entries: \(count)")
                print("Save new transcripts: \(config.saveTranscriptHistory ? "on" : "off")")
                print("Audio retention: unavailable")
            default:
                guard args.count == 3, let noun = args.first, let value = args.last else {
                    throw Invalid.usage
                }
                switch (noun, args[args.startIndex + 1]) {
                case ("history", "search") where !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                    for entry in TranscriptHistory.matching(try history.load(), query: value) {
                        print(entry.id.uuidString)
                    }
                case ("history", "export"):
                    guard let id = UUID(uuidString: value) else { throw Invalid.usage }
                    guard let entry = try history.load().first(where: { $0.id == id }) else {
                        return fail("History entry not found.", code: 1)
                    }
                    FileHandle.standardOutput.write(Data(entry.text.utf8))
                case ("config", "export"):
                    try ConfigBackup.write(ConfigBackup.read(from: configURL), to: absoluteURL(value))
                case ("config", "validate"):
                    _ = try ConfigBackup.read(from: absoluteURL(value))
                    print("Valid Flowy settings backup.")
                default: throw Invalid.usage
                }
            }
            return 0
        } catch Invalid.usage {
            return fail(usage, code: 2)
        } catch is ConfigBackup.Invalid {
            return fail("Not a supported Flowy settings backup.", code: 1)
        } catch {
            // Do not echo private directories, arguments, or decoder input.
            return fail("Could not complete the local request. Check the input and destination.", code: 1)
        }
    }

    private static func absoluteURL(_ path: String) throws -> URL {
        guard path.hasPrefix("/") else { throw Invalid.usage }
        return URL(fileURLWithPath: path)
    }

    private static func fail(_ message: String, code: Int32) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return code
    }
}
