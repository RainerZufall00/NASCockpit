import Foundation
import Synchronization
import Domain
import Networking
@testable import ProxmoxBackend

/// In-memory Proxmox Backup Server. Strict about what differs from Proxmox VE: cookie and token format, "localhost"
/// as the only node, and parameters it does not know.
final class FakePBS: HTTPTransport, Sendable {
    struct Configuration: Sendable {
        var tokenID = "nas-admin@pbs!nascockpit"
        var tokenSecret = "11111111-2222-3333-4444-555555555555"
        var requiresTFA = false
        /// The OpenID sign-in answers with a cookie instead of a ticket in the body.
        var ticketInCookie = false
        /// Before 3.3: no push jobs. Before 3.2: no list of garbage collections.
        var isOld = false
        var runningCollection = false
        /// "METHOD path" → HTTP status + message.
        var errors: [String: (Int, String)] = [:]
        /// Number of lines in the journal.
        var journalLines = 250
        /// Number of lines in every task's log, and whether the task is still writing it.
        var taskLines = 1200
        var taskIsRunning = false
    }

    struct State: Sendable {
        var config: Configuration
        var requests: [FakePVE.Recorded] = []
        var logins = 0
        var tickets: Set<String> = []
    }

    private let state: Mutex<State>

    init(_ configuration: Configuration = Configuration()) { state = Mutex(State(config: configuration)) }

    func calls(_ method: String, _ path: String) -> [FakePVE.Recorded] {
        state.withLock { $0.requests.filter { $0.method == method && $0.path == path } }
    }

    func configure(_ change: @Sendable (inout Configuration) -> Void) { state.withLock { change(&$0.config) } }

    func updatePin(spki: String?, trustedName: String?) {}
    func invalidate() {}

    func send(_ request: URLRequest) async throws -> Data { try await fetch(request).body }

    func fetch(_ request: URLRequest) async throws -> HTTPResponse {
        let path = String(request.url!.path().dropFirst("/api2/json/".count)).removingPercentEncoding ?? ""
        let params = PVERequestBuilder.parameters(of: request)
        let recorded = FakePVE.Recorded(host: request.url!.host()!, method: request.httpMethod ?? "GET", path: path, params: params, headers: request.allHTTPHeaderFields ?? [:])
        return state.withLock { state in
            state.requests.append(recorded)
            return Self.answer(recorded, &state)
        }
    }

    private static func ok(_ data: Any, total: Int? = nil) -> HTTPResponse {
        var body: [String: Any] = ["data": data]
        if let total { body["total"] = total }
        return HTTPResponse(status: 200, body: Fixture.json(body))
    }

    private static func fail(_ status: Int, _ message: String) -> HTTPResponse {
        HTTPResponse(status: status, body: Data(message.utf8))
    }

    private static func fixture(_ name: String) -> HTTPResponse { HTTPResponse(status: 200, body: Fixture.data(name)) }

    private static func jobs(_ kind: String) -> HTTPResponse {
        ok((try! JSONSerialization.jsonObject(with: Fixture.data("pbs_jobs")) as! [String: Any])[kind]!)
    }

    private static func answer(_ call: FakePVE.Recorded, _ state: inout State) -> HTTPResponse {
        let params = call.params
        let key = "\(call.method) \(call.path)"
        if let (status, message) = state.config.errors[key] { return fail(status, message) }

        func issue(_ user: String) -> (ticket: String, body: [String: Any]) {
            state.logins += 1
            // Base64 signature with the characters that need escaping in a cookie.
            let ticket = "PBS:\(user):6700000\(state.logins)::a+b/c=="
            state.tickets.insert(ticket)
            return (ticket, ["CSRFPreventionToken": "csrf-\(state.logins)", "username": user])
        }

        switch key {
        case "GET access/domains":
            return ok([["realm": "pam", "type": "pam"], ["realm": "pbs", "type": "pbs"], ["realm": "keycloak", "type": "openid"]])
        case "POST access/ticket":
            guard let user = params["username"], let password = params["password"] else { return fail(400, "parameter verification errors") }
            if params["tfa-challenge"] != nil {
                guard params["tfa-challenge"] == "PBS:!tfa!challenge", password == "totp:123456" else { return fail(401, "authentication failure") }
            } else if !state.tickets.contains(password) {
                guard password == "s3cret" else { return fail(401, "authentication failure") }
                if state.config.requiresTFA {
                    return ok(["ticket": "PBS:!tfa!challenge", "CSRFPreventionToken": "invalid", "username": user])
                }
            }
            let new = issue(user)
            return ok(new.body.merging(["ticket": new.ticket]) { $1 })
        case "POST access/openid/auth-url":
            return ok("https://idp.example/auth?state=abc")
        case "POST access/openid/login":
            let new = issue("anna@keycloak")
            guard state.config.ticketInCookie else { return ok(new.body.merging(["ticket": new.ticket]) { $1 }) }
            let value = PVERequestBuilder.escape(new.ticket)
            return HTTPResponse(status: 200, body: Fixture.json(["data": new.body.merging(["ticket-info": "PBS:anna"]) { $1 }]), cookies: ["__Host-PBSAuthCookie": value])
        default: break
        }

        // Authentication.
        if let authorization = call.headers["Authorization"] {
            guard authorization == "PBSAPIToken=\(state.config.tokenID):\(state.config.tokenSecret)" else { return fail(401, "authentication failure") }
        } else {
            let pair = (call.headers["Cookie"] ?? "").split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2, ["PBSAuthCookie", "__Host-PBSAuthCookie"].contains(pair[0]),
                  let ticket = pair[1].removingPercentEncoding, state.tickets.contains(ticket) else { return fail(401, "no authentication credentials provided") }
            if call.method != "GET", call.headers["CSRFPreventionToken"] == nil { return fail(401, "Permission check failed: missing CSRF prevention token") }
        }
        if call.path.hasPrefix("nodes/"), !call.path.hasPrefix("nodes/localhost/") { return fail(400, "no such node") }

        switch key {
        case "GET version": return ok(["version": "3.2", "release": "7", "repoid": "abc"])
        case "GET nodes/localhost/status": return fixture("pbs_status")
        case "GET nodes/localhost/disks/list":
            return ok([["name": "sda", "devpath": "/dev/sda", "disk-type": "hdd", "status": "passed", "model": "WDC WD80EFZZ", "used": "zfs"],
                       ["name": "sdb", "devpath": "/dev/sdb", "disk-type": "hdd", "status": "failed", "model": "WDC WD80EFZZ", "used": "zfs"],
                       ["name": "mmcblk0", "disk-type": "unknown", "status": "unknown", "used": "partitions"]])
        case "GET nodes/localhost/rrd": return ok([["time": 1, "netin": 1000.5, "netout": 200.0, "read_bytes": 10.0, "write_bytes": 20.0], ["time": 2]])
        case "GET status/datastore-usage": return fixture("pbs_usage")
        case "GET admin/datastore": return fixture("pbs_datastores")
        case "GET admin/datastore/main/namespace": return ok([["ns": "site/lab"], ["ns": ""], ["ns": "site", "comment": "x"]])
        case "GET admin/datastore/main/groups": return fixture("pbs_groups")
        case "GET admin/datastore/main/snapshots": return fixture("pbs_snapshots")
        case "GET admin/verify": return jobs("verify")
        case "GET admin/prune": return jobs("prune")
        case "GET admin/sync":
            if params["sync-direction"] == nil { return jobs("pull") }
            return state.config.isOld ? fail(400, "schema does not allow additional properties") : jobs("push")
        case "GET admin/gc": return state.config.isOld ? fail(404, "not found") : jobs("gc")
        case "GET nodes/localhost/tasks":
            if params["running"] == "1" {
                return ok(state.config.runningCollection ? [["upid": "UPID:pbs:gc:main", "worker_type": "garbage_collection", "worker_id": "main", "user": "root@pam", "starttime": 1]] : [])
            }
            return ok([
                ["upid": "UPID:pbs:1", "worker_type": "backup", "worker_id": "main:vm/101", "user": "pve@pbs!backup", "starttime": 1_766_530_800],
                ["upid": "UPID:pbs:2", "worker_type": "verificationjob", "worker_id": "main:v-1a2b", "user": "root@pam", "starttime": 1_766_530_000, "endtime": 1_766_530_090, "status": "verification failed - please check the log for details"],
                ["upid": "UPID:pbs:3", "worker_type": "syncjob", "worker_id": "offsite:tank:main::s-in", "user": "root@pam", "starttime": 1_766_520_000, "endtime": 1_766_520_010, "status": "WARNINGS: 2"],
                ["upid": "UPID:pbs:4", "worker_type": "zfscreate", "user": "root@pam", "starttime": 1_766_510_000, "endtime": 1_766_510_001, "status": "OK"],
            ])
        case "GET nodes/localhost/syslog":
            let start = Int(params["start"] ?? "") ?? 0, limit = Int(params["limit"] ?? "") ?? 50, count = state.config.journalLines
            if count == 0 { return ok([["n": 1, "t": "no content"]], total: 1) }
            let lines = (1...count).filter { $0 >= start }.prefix(limit).map { n -> [String: Any] in
                ["n": n, "t": "Dec 24 10:00:00 pbs proxmox-backup-proxy[700]: \(n % 2 == 0 ? "authentication failure; rhost=[::ffff:192.0.2.7]:1 user=root@pam msg=x" : "write rrd data") \(n)"]
            }
            return ok(lines, total: count)
        case "GET nodes/localhost/apt/update":
            return ok([["Package": "proxmox-backup-server", "Version": "3.2.8-1", "OldVersion": "3.2.7-1", "Title": "PBS"]])
        case "POST nodes/localhost/apt/update": return ok("UPID:pbs:00000001:00000002:00000003:67000000:aptupdate::root@pam:")
        case "GET nodes/localhost/apt/versions": return fixture("pbs_apt_versions")
        case _ where call.method == "GET" && call.path.hasSuffix("/status"):
            return ok(state.config.taskIsRunning ? ["status": "running"] : ["status": "stopped", "exitstatus": "OK"])
        case _ where call.method == "GET" && call.path.hasSuffix("/log"):
            let start = Int(params["start"] ?? "") ?? 0, limit = Int(params["limit"] ?? "") ?? 50, count = state.config.taskLines
            let lines = (1...count).filter { $0 >= start }.prefix(limit).map { n -> [String: Any] in
                ["n": n, "t": "2026-12-24T02:00:00+01:00: " + (n == count ? "TASK ERROR: verification failed" : "line \(n)")]
            }
            return ok(lines, total: count)
        case "GET admin/datastore/main/notes": return ok("before upgrade\nsecond line")
        case "PUT admin/datastore/main/notes", "PUT admin/datastore/main/protected", "DELETE admin/datastore/main/snapshots": return ok(NSNull())
        case "POST access/users/anna@keycloak/token/nascockpit-ipad":
            state.config.tokenID = "anna@keycloak!nascockpit-ipad"
            return params["privsep"] == nil ? ok(["tokenid": state.config.tokenID, "value": state.config.tokenSecret]) : fail(400, "schema does not allow additional properties")
        default:
            // Everything else is a write that answers with a task or nothing.
            return call.method == "GET" ? fail(404, "Path '\(call.path)' not found.") : ok(call.path.hasPrefix("access/") ? NSNull() : "UPID:pbs:write")
        }
    }
}
