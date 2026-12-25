// Checks an EdDSA signature the way the app will, with the public key that is built into it. The
// tools of Sparkle check only against the private key in the keychain, which could be another one.
// usage: swift check_signature.swift <public key> <signature> <file>
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 4, let key = Data(base64Encoded: arguments[1]), let signature = Data(base64Encoded: arguments[2]),
      let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
      let data = try? Data(contentsOf: URL(fileURLWithPath: arguments[3]), options: .mappedIfSafe)
else {
    FileHandle.standardError.write(Data("usage: check_signature.swift <public key> <signature> <file>\n".utf8))
    exit(2)
}
exit(publicKey.isValidSignature(signature, for: data) ? 0 : 1)
