import Foundation

private enum UpdatePolicy {
    struct Invalid: Error {
        let field: String
    }

    static func accepts(_ endpoint: String) -> Bool {
        guard let url = URL(string: endpoint), let scheme = url.scheme, let host = url.host,
              scheme == "https" || (scheme == "http" && host == "127.0.0.1"),
              url.user == nil, url.password == nil, url.fragment == nil,
              endpoint.utf8.elementsEqual(url.absoluteString.utf8),
              host.utf8.count <= 253 else { return false }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }) else { return false }
        if labels.last?.allSatisfy(\.isNumber) == true {
            guard labels.count == 4, labels.allSatisfy({ UInt8($0).map(String.init) == String($0) }) else { return false }
        }
        var authority = "\(scheme)://\(host)"
        if let port = url.port {
            guard (1...65535).contains(port) else { return false }
            authority += ":\(port)"
        }
        return endpoint.hasPrefix(authority + "/")
    }

    static func configured(in bundle: Bundle) throws -> Bool {
        let plist = bundle.bundleURL.appendingPathComponent("Contents/Info.plist")
        let data = try Data(contentsOf: plist)
        guard let raw = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let effective = bundle.infoDictionary else { throw Invalid(field: "Info.plist") }

        let identity = ["CFBundleIdentifier", "CFBundlePackageType", "CFBundleExecutable",
                        "CFBundleShortVersionString", "CFBundleVersion", "LSMinimumSystemVersion"]
        let updater = ["SUFeedURL", "SUPublicEDKey", "SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction",
                       "SUEnableAutomaticChecks", "SUAutomaticallyUpdate"]
        for field in identity + updater {
            if let alternate = raw.keys.first(where: { $0.hasPrefix(field + "-") || $0.hasPrefix(field + "~") }) {
                throw Invalid(field: alternate)
            }
            switch (raw[field], effective[field]) {
            case (nil, nil) where updater.contains(field):
                continue
            case let (a as String, b as String) where a.utf8.elementsEqual(b.utf8):
                continue
            case let (a as NSNumber, b as NSNumber) where CFGetTypeID(a) == CFBooleanGetTypeID()
                && CFGetTypeID(b) == CFBooleanGetTypeID() && a == b:
                continue
            default:
                throw Invalid(field: field)
            }
        }
        guard updater.contains(where: { effective[$0] != nil }) else { return false }
        guard let feed = effective["SUFeedURL"] as? String, accepts(feed) else { throw Invalid(field: "SUFeedURL") }
        guard let key = effective["SUPublicEDKey"] as? String,
              Data(base64Encoded: key)?.count == 32 else { throw Invalid(field: "SUPublicEDKey") }
        return true
    }
}

#if FLOWY_PACKAGE_CHECK
private func checkPackage() {
    let args = CommandLine.arguments
    guard args.count == 3 else { exit(2) }
    if args[1] == "enclosure" {
        exit(UpdatePolicy.accepts(args[2]) && !args[2].contains("?") ? 0 : 1)
    }
    guard args[1] == "bundle", let bundle = Bundle(url: URL(fileURLWithPath: args[2])) else { exit(1) }
    do {
        _ = try UpdatePolicy.configured(in: bundle)
    } catch let error as UpdatePolicy.Invalid {
        FileHandle.standardError.write(Data("Invalid package: \(error.field)\n".utf8))
        exit(1)
    } catch {
        FileHandle.standardError.write(Data("Invalid package: \(error)\n".utf8))
        exit(1)
    }
}

private let validation: Void = checkPackage()
#else
import AppKit

#if canImport(Sparkle)
import Sparkle
#endif

@MainActor
final class AutoUpdater: NSObject {
#if canImport(Sparkle)
    private var updaterController: SPUStandardUpdaterController?
#endif

    var isAvailable: Bool {
#if canImport(Sparkle)
        updaterController != nil
#else
        false
#endif
    }

    override init() {
        super.init()

#if canImport(Sparkle)
        guard (try? UpdatePolicy.configured(in: .main)) == true else {
            FlowyLog.warn("Sparkle configuration is missing or invalid")
            return
        }

        updaterController = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        FlowyLog.info("Sparkle auto-update initialized")
#else
        FlowyLog.info("Sparkle auto-update unavailable in this build")
#endif
    }

    func checkForUpdates(_ sender: Any?) {
#if canImport(Sparkle)
        updaterController?.checkForUpdates(sender)
#endif
    }
}
#endif
