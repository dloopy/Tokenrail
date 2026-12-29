import Darwin
import Foundation

// Antigravity (the IDE and the `agy` CLI) meters usage as a share of a plan
// allowance per model, not in tokens or money. Both run a language server on
// the loopback interface that answers `GetUserStatus` with each model's
// remaining fraction and reset time. This file finds that server and reads
// those quotas.
//
// Security notes:
// - Requests only ever go to 127.0.0.1, and only to ports that a process
//   owned by the current user is verifiably listening on.
// - The server's CSRF token is read from that process and held in memory for
//   one request. It is never logged, persisted, or shown.

/// One way to reach a running Antigravity language server.
public struct AntigravityEndpoint: Sendable, Equatable, CustomStringConvertible {
    public var pid: pid_t
    public var port: Int
    /// `nil` means unknown: try plain HTTP first, then HTTPS.
    public var secure: Bool?
    public var csrfToken: String

    public init(pid: pid_t, port: Int, secure: Bool?, csrfToken: String) {
        self.pid = pid
        self.port = port
        self.secure = secure
        self.csrfToken = csrfToken
    }

    /// Redacted, so endpoints are safe to print.
    public var description: String { "Antigravity(pid: \(pid), port: \(port))" }
}

public protocol AntigravityLocating: Sendable {
    func endpoints() -> [AntigravityEndpoint]
}

// MARK: - Parsing

public enum AntigravityQuotaParser {
    /// Reads per-model quotas from a `GetUserStatus` response.
    ///
    /// Variants of one model ("Gemini 4 Hydrogen (High)", "… (Low)") share an
    /// allowance, so they are folded into one line. Disabled models and
    /// models without quota data are skipped. Proto3 JSON omits zero values,
    /// so a quota with a reset time but no `remainingFraction` is exhausted.
    public static func parse(_ data: Data) throws -> [QuotaUsage] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = root["userStatus"] as? [String: Any],
              let configData = status["cascadeModelConfigData"] as? [String: Any],
              let configs = configData["clientModelConfigs"] as? [[String: Any]]
        else { throw UsageError.badResponse }

        var byFamily: [String: QuotaUsage] = [:]
        var order: [String] = []
        for config in configs {
            if (config["disabled"] as? Bool) == true { continue }
            guard let label = config["label"] as? String, !label.isEmpty,
                  let quota = config["quotaInfo"] as? [String: Any], !quota.isEmpty
            else { continue }
            let remaining = (quota["remainingFraction"] as? NSNumber)?.doubleValue ?? 0
            let reset = (quota["resetTime"] as? String).flatMap { ISOTimestamp.parse($0) }
            let family = familyName(label)
            let usage = QuotaUsage(name: family, used: 1 - remaining, resetsAt: reset)
            if let existing = byFamily[family] {
                if usage.used > existing.used { byFamily[family] = usage }
            } else {
                byFamily[family] = usage
                order.append(family)
            }
        }
        return order.compactMap { byFamily[$0] }
    }

    /// "Gemini 4 Hydrogen (High)" → "Gemini 4 Hydrogen".
    static func familyName(_ label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "("), open > trimmed.startIndex else { return trimmed }
        let base = trimmed[..<open].trimmingCharacters(in: .whitespaces)
        return base.isEmpty ? trimmed : base
    }
}

// MARK: - Client

/// Reads quotas from whichever Antigravity server is running, remembering
/// the last one that answered so steady-state refreshes cost one request.
public actor AntigravityClient {
    static let path = "/exa.language_server_pb.LanguageServerService/GetUserStatus"
    static let body = Data(#"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","locale":"en"}}"#.utf8)

    private let locator: any AntigravityLocating
    private let transport: any HTTPTransport
    private var preferred: (endpoint: AntigravityEndpoint, secure: Bool)?

    public init(locator: any AntigravityLocating = AntigravityLocator(), transport: any HTTPTransport = LoopbackTransport()) {
        self.locator = locator
        self.transport = transport
    }

    public func fetchQuotas() async throws -> [QuotaUsage] {
        var attempts: [(AntigravityEndpoint, Bool)] = []
        let found = locator.endpoints()
        if let preferred, found.contains(preferred.endpoint) { attempts.append((preferred.endpoint, preferred.secure)) }
        for endpoint in found {
            for secure in endpoint.secure.map({ [$0] }) ?? [false, true] where !attempts.contains(where: { $0.0 == endpoint && $0.1 == secure }) {
                attempts.append((endpoint, secure))
            }
        }
        guard !attempts.isEmpty else { throw UsageError.appNotRunning("Antigravity") }

        var lastError: UsageError = .appNotRunning("Antigravity")
        for (endpoint, secure) in attempts.prefix(12) {
            do {
                let (data, response) = try await transport.get(Self.request(endpoint, secure: secure))
                switch response.statusCode {
                case 200..<300:
                    let quotas = try AntigravityQuotaParser.parse(data)
                    preferred = (endpoint, secure)
                    guard !quotas.isEmpty else { throw UsageError.notAvailable("Antigravity reported no quotas") }
                    return quotas
                case 401, 403:
                    lastError = .notAvailable("Sign in to Antigravity")
                default:
                    lastError = .badResponse
                }
            } catch let error as UsageError where error != .badResponse {
                throw error
            } catch {
                continue // wrong protocol or port; try the next one
            }
        }
        preferred = nil
        throw lastError
    }

    static func request(_ endpoint: AntigravityEndpoint, secure: Bool) -> URLRequest {
        var components = URLComponents()
        components.scheme = secure ? "https" : "http"
        components.host = "127.0.0.1"
        components.port = endpoint.port
        components.path = path
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(endpoint.csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        return request
    }
}

/// Transport for the loopback language server: refuses any host other than
/// 127.0.0.1, follows no redirects, and accepts the server's self-signed
/// certificate for that host only.
public final class LoopbackTransport: NSObject, HTTPTransport, URLSessionDelegate {
    private let session: URLSession

    public override init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 6
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = [:] // never route loopback through a proxy
        let delegate = TrustLoopback()
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        super.init()
    }

    deinit { session.invalidateAndCancel() }

    public func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, url.host == "127.0.0.1", url.scheme == "http" || url.scheme == "https" else {
            throw UsageError.badResponse
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UsageError.badResponse }
        return (data, http)
    }

    private final class TrustLoopback: RedirectRefuser, @unchecked Sendable {
        func urlSession(
            _ session: URLSession, didReceive challenge: URLAuthenticationChallenge
        ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            let space = challenge.protectionSpace
            guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  space.host == "127.0.0.1", let trust = space.serverTrust
            else { return (.performDefaultHandling, nil) }
            return (.useCredential, URLCredential(trust: trust))
        }
    }
}

// MARK: - Discovery

/// Finds Antigravity language servers owned by the current user:
/// 1. daemon files the `agy` CLI writes to `~/.gemini/*/daemon/*.json`;
/// 2. running `language_server` processes inside `Antigravity.app`, whose
///    CSRF token is a launch argument.
/// Either way the port must be one the process is actually listening on.
public struct AntigravityLocator: AntigravityLocating {
    let geminiRoot: URL

    public init(geminiRoot: URL = URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".gemini")) {
        self.geminiRoot = geminiRoot
    }

    public func endpoints() -> [AntigravityEndpoint] {
        var result = daemonEndpoints()
        let known = Set(result.map(\.pid))
        result += processEndpoints().filter { !known.contains($0.pid) }
        return result
    }

    private struct DaemonFile: Decodable {
        var pid: Int32
        var httpPort: Int?
        var httpsPort: Int?
        var csrfToken: String?
    }

    func daemonEndpoints() -> [AntigravityEndpoint] {
        let fm = FileManager.default
        guard let products = try? fm.contentsOfDirectory(at: geminiRoot, includingPropertiesForKeys: nil) else { return [] }
        var endpoints: [AntigravityEndpoint] = []
        for product in products where product.lastPathComponent.hasPrefix("antigravity") {
            let daemon = product.appending(path: "daemon")
            guard let files = try? fm.contentsOfDirectory(at: daemon, includingPropertiesForKeys: nil) else { continue }
            for file in files where file.pathExtension == "json" {
                guard let attributes = try? fm.attributesOfItem(atPath: file.path),
                      (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                      (attributes[.size] as? NSNumber)?.intValue ?? .max < 64 * 1024,
                      let data = try? Data(contentsOf: file),
                      let info = try? JSONDecoder().decode(DaemonFile.self, from: data),
                      let token = info.csrfToken, Self.isPlausibleToken(token),
                      ProcessInfoReader.isOwnedByCurrentUser(info.pid)
                else { continue }
                let listening = ProcessInfoReader.listeningTCPPorts(info.pid)
                if let port = info.httpPort, port > 0, listening.contains(port) {
                    endpoints.append(AntigravityEndpoint(pid: info.pid, port: port, secure: false, csrfToken: token))
                }
                if let port = info.httpsPort, port > 0, listening.contains(port) {
                    endpoints.append(AntigravityEndpoint(pid: info.pid, port: port, secure: true, csrfToken: token))
                }
            }
        }
        return endpoints
    }

    func processEndpoints() -> [AntigravityEndpoint] {
        var endpoints: [AntigravityEndpoint] = []
        for pid in ProcessInfoReader.allPIDs() where ProcessInfoReader.isOwnedByCurrentUser(pid) {
            guard let path = ProcessInfoReader.executablePath(pid),
                  path.hasSuffix("/Antigravity.app/Contents/Resources/bin/language_server"),
                  let arguments = ProcessInfoReader.arguments(pid),
                  let token = Self.flag("csrf_token", in: arguments), Self.isPlausibleToken(token)
            else { continue }
            // Skip the extension host's port: it speaks a different protocol.
            let skip = Self.flag("extension_server_port", in: arguments).flatMap(Int.init)
            for port in ProcessInfoReader.listeningTCPPorts(pid).sorted() where port != skip {
                endpoints.append(AntigravityEndpoint(pid: pid, port: port, secure: nil, csrfToken: token))
            }
        }
        return endpoints
    }

    /// Value of `--name value` or `--name=value`.
    static func flag(_ name: String, in arguments: [String]) -> String? {
        for (index, argument) in arguments.enumerated() {
            if argument == "--\(name)", index + 1 < arguments.count { return arguments[index + 1] }
            if argument.hasPrefix("--\(name)=") { return String(argument.dropFirst(name.count + 3)) }
        }
        return nil
    }

    /// Tokens are UUID-like; anything else could inject header content.
    static func isPlausibleToken(_ token: String) -> Bool {
        (8...128).contains(token.utf8.count)
            && token.utf8.allSatisfy { $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
    }
}

/// Thin wrappers over libproc and sysctl.
enum ProcessInfoReader {
    static func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard filled > 0 else { return [] }
        return Array(pids.prefix(Int(filled))).filter { $0 > 0 }
    }

    static func isOwnedByCurrentUser(_ pid: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return info.pbi_uid == getuid()
    }

    static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    /// argv via `KERN_PROCARGS2`: argc, exec path, padding, then argv.
    static func arguments(_ pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 } // exec path
        while index < size, buffer[index] == 0 { index += 1 } // padding
        var arguments: [String] = []
        while arguments.count < argc, index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments
    }

    /// Ports the process accepts IPv4 loopback connections on.
    static func listeningTCPPorts(_ pid: pid_t) -> Set<Int> {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard filled > 0 else { return [] }
        var ports: Set<Int> = []
        for fd in fds.prefix(Int(filled) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.stride)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP)
            else { continue }
            let tcp = info.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
            // Must answer on 127.0.0.1: another program can hold the same port
            // there while this one listens only on ::1 or a network address.
            let address = UInt32(bigEndian: tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4.s_addr)
            guard Int32(tcp.tcpsi_ini.insi_vflag) & INI_IPV4 != 0, address == INADDR_ANY || address == INADDR_LOOPBACK else { continue }
            let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
            if port > 0 { ports.insert(port) }
        }
        return ports
    }
}
