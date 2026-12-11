import Foundation
import Testing
@testable import Search

// iCloud Passwords stays off (Fork/ExtensionCompatibility.swift): by its store
// id, or an unpacked copy by its public manifest key; nothing else is caught.
// Apple's public manifest key, not a credential.
private let iCloudPublicKey = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAk4xPYZla5XqlDN0PPiLCQAYRqdaR06jSl3sntEE5jHoe7XldFqhsdBSp4L8mozwjCwi6z5YtEpTV1L2k4WYmDuiwoH7YKGlQD/YbC8QMcPvGLWOr8WYfXWtECKv0Nx7Tahk8nCIDWgJVm8YmPIDhPv4o5VVrq6aUveCKvTOskHWFyRzSTC2VKpzIVX7F65UzqqOmqLfMpo6lfaLcKSC7G6oQLA/wS7hcGZEwZ11si6XWR4o/hDuUSt6zdacy/sc7H80eH3lMnEmvb6HoB7+KvxfGIU7dqRmhA/w/X0qkiIJYeoo4tZrNxBj7TTLz9hnHUbMRwJqsoIU+pkoprgFWDQIDAQAB"

@Test func onlyIncompatibleExtensionsAreBlocked() throws {
    let policy = ExtensionCompatibility.self
    #expect(policy.reason(id: policy.iCloudPasswords) == policy.iCloudReason)
    #expect(policy.reason(id: policy.iCloudPasswords.uppercased()) == policy.iCloudReason)
    #expect(policy.reason(id: "local-12345678", manifestKey: iCloudPublicKey) == policy.iCloudReason)
    #expect(policy.reason(id: "aeblfdkhhhdcdjpifhhbdiojplfjncoa") == nil) // 1Password
    #expect(policy.reason(id: "local-example", manifestKey: Data("unrelated".utf8).base64EncodedString()) == nil)
    #expect(policy.reason(id: "local-example", manifestKey: "not base64!") == nil)

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let manifest = folder.appendingPathComponent("manifest.json")
    #expect(policy.reason(id: "local-example", folder: folder) == nil) // no manifest
    try JSONSerialization.data(withJSONObject: ["name": "Localized", "key": iCloudPublicKey]).write(to: manifest)
    #expect(policy.reason(id: "local-example", folder: folder) == policy.iCloudReason)
    try JSONSerialization.data(withJSONObject: ["name": "iCloud Passwords", "permissions": ["nativeMessaging"]]).write(to: manifest)
    #expect(policy.reason(id: "local-example", folder: folder) == nil) // a name is not an identity
}
