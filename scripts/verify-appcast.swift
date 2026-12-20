import CryptoKit
import Foundation

func reject(_ field: String) -> Never {
    FileHandle.standardError.write(Data("Invalid appcast: \(field)\n".utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 6 else { reject("arguments") }
let version = args[1]
let base = args[3]
let dmg = URL(fileURLWithPath: args[4])
let data = try Data(contentsOf: URL(fileURLWithPath: args[5]))
let document = try XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever)
let namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"

func single(_ path: String) throws -> XMLNode {
    let nodes = try document.nodes(forXPath: path)
    guard nodes.count == 1, let node = nodes.first else { reject(path) }
    return node
}

let item = "/rss/channel/item"
guard document.dtd == nil,
      try single("//channel").parent?.name == "rss",
      try single("//item") === single(item),
      try single("//enclosure") === single(item + "/enclosure"),
      dmg.lastPathComponent == "Flowy-\(version).dmg" else { reject("structure or asset") }

for (name, value) in [("version", args[2]), ("shortVersionString", version), ("minimumSystemVersion", "13.0")] {
    let node = try single(item + "/*[local-name()='\(name)']")
    guard node.uri == namespace, node.stringValue == value else { reject(name) }
}
let enclosure = item + "/enclosure"
let asset = "\(base)/\(dmg.lastPathComponent)"
let policy = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/Flowy/AutoUpdater.swift")
let check = try Process.run(URL(fileURLWithPath: "/usr/bin/swift"),
                            arguments: ["-D", "FLOWY_PACKAGE_CHECK", policy.path, "enclosure", asset])
check.waitUntilExit()
guard check.terminationStatus == 0 else { reject("enclosure URL") }
let bytes = try Data(contentsOf: dmg, options: .mappedIfSafe)
for (name, value) in [("url", asset), ("length", String(bytes.count)),
                      ("type", "application/x-apple-diskimage")] {
    guard try single(enclosure + "/@\(name)").stringValue?.utf8.elementsEqual(value.utf8) == true else { reject(name) }
}
let attribute = try single(enclosure + "/@*[local-name()='edSignature']")
guard try document.nodes(forXPath: enclosure + "/@*").count == 4,
      attribute.uri == namespace, let encoded = attribute.stringValue,
      let signature = Data(base64Encoded: encoded),
      let key = ProcessInfo.processInfo.environment["FLOWY_SPARKLE_PUBLIC_ED_KEY"],
      let raw = Data(base64Encoded: key),
      try Curve25519.Signing.PublicKey(rawRepresentation: raw).isValidSignature(signature, for: bytes)
else { reject("enclosure signature or public key") }
print(encoded)
