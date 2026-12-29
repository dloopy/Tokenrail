import Foundation
import Network
import Testing
@testable import TokenrailCore

/// Answers every connection with a redirect and counts them.
private final class RedirectingServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var count = 0
    var hits: Int { lock.withLock { count } }
    var port: Int { Int(listener.port?.rawValue ?? 0) }

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.lock.withLock { self.count += 1 }
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                let reply = "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(self.port)/stolen\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready, .failed:
                    listener.stateUpdateHandler = nil
                    ready.resume()
                default: break
                }
            }
            listener.start(queue: .global())
        }
    }

    deinit { listener.cancel() }
}

@Suite("Hardening")
struct HardeningTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "tokenrail-hardening-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        return url
    }

    private func mode(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }

    @Test func redirectsAreNeverFollowed() async throws {
        let server = try await RedirectingServer()
        try #require(server.port > 0)
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(server.port)/start")))
        request.setValue("secret-token", forHTTPHeaderField: "X-Codeium-Csrf-Token")
        let (_, response) = try await LoopbackTransport().get(request)
        #expect(response.statusCode == 302)
        #expect(server.hits == 1)
    }

    @Test func adminTransportOnlyTalksToTheProviders() async throws {
        #expect(URLSessionTransport.isAllowed(URL(string: "https://api.anthropic.com/v1/x")))
        #expect(URLSessionTransport.isAllowed(URL(string: "https://api.openai.com/v1/x")))
        for url in ["http://api.anthropic.com/", "https://api.anthropic.com.evil.test/", "https://evil.test/api.openai.com", "https://api.openai.com@evil.test/"] {
            #expect(!URLSessionTransport.isAllowed(URL(string: url)), "\(url)")
        }
        let elsewhere = URLRequest(url: try #require(URL(string: "https://evil.test/")))
        await #expect(throws: UsageError.badResponse) { _ = try await URLSessionTransport().get(elsewhere) }
    }

    @Test func supportFolderIsTightenedOnWrite() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "data.json")
        try SecureFile.write(Data("one".utf8), to: file)
        try SecureFile.write(Data("two".utf8), to: file)
        #expect(try mode(folder) == 0o700)
        #expect(try mode(file) == 0o600)
        #expect(try String(contentsOf: file, encoding: .utf8) == "two")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["data.json"])
    }

    @Test func symlinkedClaudeSettingsStayALinkAndKeepPermissions() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let real = folder.appending(path: "dotfiles-settings.json")
        let link = folder.appending(path: "settings.json")
        let support = folder.appending(path: "support")
        let backup = support.appending(path: "claude-settings-backup.json")
        let original = "{\n  \"model\": \"opus\"\n}\n"
        try Data(original.utf8).write(to: real)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: real.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        try StatusLineInstaller.apply(install: true, tapPath: "/Applications/T.app/T", settingsURL: link, support: support)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
        #expect(try StatusLineInstaller.isInstalled(settings: String(contentsOf: real, encoding: .utf8)))
        #expect(try mode(real) == 0o640)
        // The backup may hold API keys: private, and never beside the dotfiles.
        #expect(try mode(backup) == 0o600)
        #expect(try String(contentsOf: backup, encoding: .utf8) == original)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["dotfiles-settings.json", "settings.json", "support"])

        try StatusLineInstaller.apply(install: false, tapPath: "/Applications/T.app/T", settingsURL: link, support: support)
        #expect(try JSONSerialization.jsonObject(with: Data(contentsOf: real)) as? [String: String] == ["model": "opus"])
        #expect(!FileManager.default.fileExists(atPath: backup.path))
    }

    @Test func newClaudeSettingsArePrivate() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "settings.json")
        try StatusLineInstaller.apply(install: true, tapPath: "/Applications/T.app/T", settingsURL: url, support: folder.appending(path: "support"))
        #expect(try mode(url) == 0o600)
    }
}
