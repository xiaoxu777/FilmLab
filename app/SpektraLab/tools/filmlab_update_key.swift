// filmlab_update_key.swift — FilmLab's update key (Ed25519), kept the way Sparkle's generate_keys keeps it: a 32-byte
// seed, base64, in the login keychain as a generic password (service "https://sparkle-project.org", account
// "FilmLab"), so Sparkle's own `sign_update --account FilmLab` could sign with it too.
//
//   swift tools/filmlab_update_key.swift generate              # once, by the owner: make the key (or show the one there)
//   swift tools/filmlab_update_key.swift public                # the public key (first of FilmLabUpdateKey.publicKeys)
//   swift tools/filmlab_update_key.swift sign <file>           # base64 sparkle:edSignature of the file's bytes
//   swift tools/filmlab_update_key.swift sign <file> --key-file <seed-file>     # with a key file instead (tests)
//   swift tools/filmlab_update_key.swift public --key-file <seed-file>
//   swift tools/filmlab_update_key.swift test-key <seed-file>  # a throwaway key in a file, for checks only
//   swift tools/filmlab_update_key.swift verify <file> <signature> <public-key>
//   … --account FilmLab-spare                                 # any command, on the spare key instead
//
// The private key is never printed. Nothing here touches the network.
import CryptoKit
import Foundation
import Security

let service = "https://sparkle-project.org"
var account = "FilmLab"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("filmlab_update_key: \(message)\n".utf8))
    exit(1)
}

func query() -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
     kSecAttrAccount as String: account, kSecAttrProtocol as String: kSecAttrProtocolSSH]
}

func keychainSeed() -> Data? {
    var item: CFTypeRef?
    var q = query()
    q[kSecReturnData as String] = true
    let status = SecItemCopyMatching(q as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = item as? Data, let seed = Data(base64Encoded: data) else {
        fail("could not read the update key from the keychain (status \(status))")
    }
    return seed
}

func fileSeed(_ path: String) -> Data {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8),
          let seed = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
        fail("could not read a key from \(path)")
    }
    return seed
}

func privateKey(_ seed: Data) -> Curve25519.Signing.PrivateKey {
    // Sparkle's new format is the 32-byte seed; its old format is 64 private + 32 public bytes, seed first.
    let raw = seed.count == 96 ? seed.prefix(32) : seed
    guard raw.count == 32, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        fail("the key is not an Ed25519 seed")
    }
    return key
}

var args = Array(CommandLine.arguments.dropFirst())
// --account <name>: another key under the same service. The spare key (FilmLabUpdateKey.publicKeys, second entry) is
// made as `generate --account FilmLab-spare`, copied to the owner's password manager, and may then leave this Mac.
if let i = args.firstIndex(of: "--account") {
    guard i + 1 < args.count, !args[i + 1].isEmpty else { fail("--account needs a name") }
    account = args[i + 1]
    args.removeSubrange(i...(i + 1))
}
var keyFile: String?
if let i = args.firstIndex(of: "--key-file") {
    guard i + 1 < args.count else { fail("--key-file needs a path") }
    keyFile = args[i + 1]
    args.removeSubrange(i...(i + 1))
}
func seed() -> Data {
    if let keyFile { return fileSeed(keyFile) }
    guard let s = keychainSeed() else { fail("no update key in the keychain yet: run `generate` first") }
    return s
}

switch args.first {
case "generate":
    if let existing = keychainSeed() {
        print("The keychain already has the update key \"\(account)\". Public key:")
        print(privateKey(existing).publicKey.rawRepresentation.base64EncodedString())
        exit(0)
    }
    let key = Curve25519.Signing.PrivateKey()
    let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
    var q = query()
    q[kSecAttrLabel as String] = "Private key for signing FilmLab updates"
    q[kSecAttrComment as String] = "Public key (in FilmLabUpdateKey.publicKeys):\n\n\(publicKey)"
    q[kSecAttrDescription as String] = "private key"
    q[kSecAttrIsSensitive as String] = true
    q[kSecValueData as String] = key.rawRepresentation.base64EncodedData()
    let status = SecItemAdd(q as CFDictionary, nil)
    guard status == errSecSuccess else { fail("could not add the key to the keychain (status \(status))") }
    print("Made the update key \"\(account)\" in the login keychain. Back it up now (Keychain Access: search sparkle-project.org). Public key:")
    print(publicKey)
case "public":
    print(privateKey(seed()).publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard args.count == 2, let data = try? Data(contentsOf: URL(fileURLWithPath: args[1]), options: .mappedIfSafe) else {
        fail("usage: sign <file> [--key-file <seed-file>]")
    }
    let key = privateKey(seed())
    let signature = try key.signature(for: data)
    guard key.publicKey.isValidSignature(signature, for: data) else { fail("the signature did not verify") }
    print(signature.base64EncodedString())
case "test-key":
    guard args.count == 2 else { fail("usage: test-key <seed-file>") }
    let key = Curve25519.Signing.PrivateKey()
    FileManager.default.createFile(atPath: args[1], contents: Data((key.rawRepresentation.base64EncodedString() + "\n").utf8),
                                   attributes: [.posixPermissions: 0o600])
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "verify":
    guard args.count == 4, let data = try? Data(contentsOf: URL(fileURLWithPath: args[1]), options: .mappedIfSafe),
          let signature = Data(base64Encoded: args[2]), let raw = Data(base64Encoded: args[3]),
          let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else {
        fail("usage: verify <file> <signature> <public-key>")
    }
    if publicKey.isValidSignature(signature, for: data) { print("valid") } else { print("INVALID"); exit(1) }
default:
    fail("usage: generate | public | sign <file> | test-key <seed-file> | verify <file> <sig> <pub>  [--key-file <seed-file>]")
}
