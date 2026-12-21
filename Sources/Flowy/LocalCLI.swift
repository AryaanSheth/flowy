import Foundation

enum LocalCLI {
    private static let usage = """
    Usage: Flowy --local [--state-dir /absolute/directory] <command>
      status                       Show local storage status, not live recording status
      history search <query>       Print matching entry IDs without transcript text
      history export <id>          Write one saved transcript to stdout
      config export </path>        Write saved settings to a new private file
      config validate </path>      Validate a settings backup without applying it

    Flowy --local record           Request a recording; no --state-dir
    Flowy --local record stop      Request to end that recording; no --state-dir
    Nothing launches Flowy. For record, leave the configured app running in the
    background in this login session. Within 30 seconds choose Review CLI Recording…
    in its menu and confirm. Requires completed setup, Apple on-device speech,
    microphone and speech access, Clipboard only, secure-field protection on,
    Ollama and translation off. A stop request only applies to a confirmed
    CLI-started recording and must also be confirmed in Flowy. You can always
    stop or cancel manually from Flowy.
    """

    private enum Invalid: Error { case usage }

    static func run(_ arguments: [String], post: (Notification) -> Void = { request in
        DistributedNotificationCenter.default().postNotificationName(
            request.name, object: request.object as? String, userInfo: nil, deliverImmediately: true
        )
    }) -> Int32 {
        if arguments == ["record"] {
            post(CLIRecordingRequest.make())
            print("Posted only; delivery and recording are not confirmed. Within 30 seconds choose Review CLI Recording… in Flowy’s menu. See --local help for requirements.")
            return 0
        }
        if arguments == ["record", "stop"] {
            post(CLIRecordingRequest.make(stopping: true))
            print("Posted only; delivery and stopping are not confirmed. Within 30 seconds choose Review CLI Stop… in Flowy’s menu.")
            return 0
        }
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
