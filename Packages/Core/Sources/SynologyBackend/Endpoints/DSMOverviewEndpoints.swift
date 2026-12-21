import Foundation
import Domain

// UPS, certificates, Auto Block and Task Scheduler. Not documented by Synology. Parameters and answers follow
// several open-source clients that were tested against DSM 7.2 – 7.4.
// UNVERIFIED on the developer's own NAS.

extension DSMEndpoints {
    enum UPS {
        static let api = "SYNO.Core.ExternalDevice.UPS"

        static var get: DSMEndpoint<UPSDTO> {
            DSMEndpoint(api: api, method: "get", versions: 1...1)
        }
    }

    enum Certificate {
        static let api = "SYNO.Core.Certificate.CRT"

        static var list: DSMEndpoint<CertificateListDTO> {
            DSMEndpoint(api: api, method: "list", versions: 1...1, timeout: 20)
        }
    }

    enum AutoBlock {
        static let api = "SYNO.Core.Security.AutoBlock.Rules"
        /// `delete` of an address that is not on the list (any more).
        static let notListedCode = 5106

        static func list(offset: Int) -> DSMEndpoint<BlockListDTO> {
            DSMEndpoint(api: api, method: "list", versions: 1...1, params: [
                "type": jsonString("deny"), "offset": String(offset), "limit": String(pageSize),
            ], timeout: 20)
        }

        static let pageSize = 1000

        static func delete(_ address: String) -> DSMEndpoint<EmptyResponse> {
            DSMEndpoint(api: api, method: "delete", versions: 1...1, params: [
                "type": jsonString("deny"), "ip": jsonArray([address]),
            ], isWrite: true, timeout: 20)
        }
    }

    enum TaskScheduler {
        static let api = "SYNO.Core.TaskScheduler"

        static var list: DSMEndpoint<ScheduledTaskListDTO> {
            DSMEndpoint(api: api, method: "list", versions: 1...3, params: [
                "sort_by": jsonString("name"), "sort_direction": jsonString("ASC"), "offset": "0", "limit": "500",
            ], timeout: 20)
        }

        static func runs(of id: Int) -> DSMEndpoint<[ScheduledTaskRunDTO]> {
            DSMEndpoint(api: api, method: "get_history_status_list", versions: 1...1, params: ["id": String(id)], timeout: 20)
        }

        /// Exactly version 2: version 1 reports success without running anything.
        static func run(_ id: Int, owner: String) -> DSMEndpoint<EmptyResponse> {
            let task = #"[{"id":\#(id),"real_owner":\#(jsonString(owner))}]"#
            return DSMEndpoint(api: api, method: "run", versions: 2...2, params: ["tasks": task], isWrite: true, timeout: 30)
        }
    }
}

struct UPSDTO: Decodable, Sendable {
    let enabled: Bool?
    let manufacturer: String?
    let model: String?
    let status: String?
    let charge: Double?
    let runtime: Double?

    private enum CodingKeys: String, CodingKey { case enable, manufacture, model, status, charge, runtime }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.lossyBool(.enable)
        manufacturer = c.lossyString(.manufacture)
        model = c.lossyString(.model)
        status = c.lossyString(.status)
        charge = c.lossyDouble(.charge)
        runtime = c.lossyDouble(.runtime)
    }
}

struct CertificateListDTO: Decodable, Sendable {
    struct Certificate: Decodable, Sendable {
        let id: String
        let description: String?
        let isDefault: Bool
        let commonName: String?
        let alternativeNames: [String]
        let issuer: String?
        let validUntil: String?
        let services: [String]

        private enum CodingKeys: String, CodingKey { case id, desc, is_default, subject, issuer, valid_till, services }
        private enum NameKeys: String, CodingKey { case common_name, sub_alt_name, organization }

        struct Service: Decodable, Sendable {
            let name: String

            private enum CodingKeys: String, CodingKey { case display_name, service }

            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                name = c.lossyString(.display_name) ?? c.lossyString(.service) ?? ""
            }
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard let id = c.lossyString(.id) else {
                throw DecodingError.keyNotFound(CodingKeys.id, .init(codingPath: c.codingPath, debugDescription: "certificate without id"))
            }
            self.id = id
            description = c.lossyString(.desc)
            isDefault = c.lossyBool(.is_default) ?? false
            let subject = try? c.nestedContainer(keyedBy: NameKeys.self, forKey: .subject)
            commonName = subject?.lossyString(.common_name)
            alternativeNames = subject?.lossyArray(String.self, .sub_alt_name) ?? []
            let issuer = try? c.nestedContainer(keyedBy: NameKeys.self, forKey: .issuer)
            self.issuer = issuer?.lossyString(.organization) ?? issuer?.lossyString(.common_name)
            validUntil = c.lossyString(.valid_till)
            services = c.lossyArray(Service.self, .services).map(\.name).filter { !$0.isEmpty }
        }
    }

    let certificates: [Certificate]

    private enum CodingKeys: String, CodingKey { case certificates }

    init(from decoder: any Decoder) throws {
        certificates = try decoder.container(keyedBy: CodingKeys.self).lossyArray(Certificate.self, .certificates)
    }
}

struct BlockListDTO: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let address: String
        let recorded: String?
        let expires: String?

        private enum CodingKeys: String, CodingKey { case ip, record_date, recorded_time, expire_date, expire_time }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard let ip = c.lossyString(.ip), !ip.isEmpty else {
                throw DecodingError.keyNotFound(CodingKeys.ip, .init(codingPath: c.codingPath, debugDescription: "entry without address"))
            }
            address = ip
            recorded = c.lossyString(.record_date) ?? c.lossyString(.recorded_time)
            expires = c.lossyString(.expire_date) ?? c.lossyString(.expire_time)
        }
    }

    let entries: [Entry]
    let total: Int?

    private enum CodingKeys: String, CodingKey { case ip_info, total }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = c.lossyArray(Entry.self, .ip_info)
        total = c.lossyInt(.total)
    }
}

struct ScheduledTaskListDTO: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        let id: Int
        let name: String?
        let action: String?
        let owner: String?
        let realOwner: String?
        let enabled: Bool
        let nextRun: String?

        private enum CodingKeys: String, CodingKey { case id, name, action, owner, real_owner, enable, next_trigger_time }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // Triggered tasks (at boot-up) have no numeric id and cannot be started with this call.
            guard let id = c.lossyInt(.id) else {
                throw DecodingError.keyNotFound(CodingKeys.id, .init(codingPath: c.codingPath, debugDescription: "task without id"))
            }
            self.id = id
            name = c.lossyString(.name)
            action = c.lossyString(.action)
            owner = c.lossyString(.owner)
            realOwner = c.lossyString(.real_owner)
            enabled = c.lossyBool(.enable) ?? false
            nextRun = c.lossyString(.next_trigger_time)
        }
    }

    let tasks: [Item]

    private enum CodingKeys: String, CodingKey { case tasks }

    init(from decoder: any Decoder) throws {
        tasks = try decoder.container(keyedBy: CodingKeys.self).lossyArray(Item.self, .tasks)
    }
}

struct ScheduledTaskRunDTO: Decodable, Sendable {
    let start: String?
    let stop: String?
    let exitCode: Int?

    private enum CodingKeys: String, CodingKey { case start_time, stop_time, exit_code }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = c.lossyString(.start_time)
        stop = c.lossyString(.stop_time)
        exitCode = c.lossyInt(.exit_code)
    }
}

extension DSMMapping {
    /// `nil` when UPS support is off in DSM.
    static func ups(_ dto: UPSDTO) -> UPSInfo? {
        guard dto.enabled == true else { return nil }
        let name = [dto.manufacturer, dto.model].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return UPSInfo(
            name: name.isEmpty ? String(localized: "UPS") : name.joined(separator: " "),
            power: upsPower(dto.status),
            // Without a working connection DSM reports 0 %, which would look like an empty battery.
            charge: dto.charge.flatMap { $0 > 0 ? min(1, $0 / 100) : nil },
            runtime: dto.runtime.flatMap { $0 > 0 ? $0 : nil }
        )
    }

    /// Seen: "usb_ups_status_online". On battery the clients expect "onbatt" in the text, a low battery "lowbatt".
    static func upsPower(_ status: String?) -> UPSInfo.Power {
        guard let status = status?.lowercased() else { return .unknown }
        if status.contains("low") { return .lowBattery }
        if status.contains("onbatt") || status.contains("on_batt") { return .onBattery }
        return status.hasSuffix("online") ? .online : .unknown
    }

    static func certificates(_ dto: CertificateListDTO) -> [CertificateItem] {
        dto.certificates
            .map { item in
                let description = item.description?.trimmingCharacters(in: .whitespaces) ?? ""
                return CertificateItem(
                    id: item.id,
                    name: item.commonName ?? (description.isEmpty ? item.id : description),
                    issuer: item.issuer,
                    alternativeNames: item.alternativeNames,
                    validUntil: item.validUntil.flatMap(parseCertificateDate),
                    isDefault: item.isDefault,
                    services: item.services
                )
            }
            .sorted { ($0.validUntil ?? .distantFuture) < ($1.validUntil ?? .distantFuture) }
    }

    /// OpenSSL format: "Mar 15 23:59:59 2027 GMT", single-digit days padded with a space.
    static func parseCertificateDate(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "MMM d HH:mm:ss yyyy"
        let words = string.split(separator: " ").filter { $0 != "GMT" && $0 != "UTC" }
        return formatter.date(from: words.joined(separator: " "))
    }

    static func blockedAddresses(_ entries: [BlockListDTO.Entry]) -> [BlockedAddress] {
        entries
            .map { BlockedAddress(address: $0.address, blockedAt: $0.recorded.flatMap(parseDSMDate), expires: $0.expires.flatMap(parseDSMDate)) }
            .sorted { ($0.blockedAt ?? .distantPast) > ($1.blockedAt ?? .distantPast) }
    }

    /// Epoch seconds, or a date with or without seconds. 0 stands for "never".
    static func parseDSMDate(_ string: String) -> Date? {
        if let seconds = Double(string) { return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil }
        return parseConnectionTime(string) ?? parseBackupTime(string)
    }

    static func scheduledTasks(_ dto: ScheduledTaskListDTO) -> [ScheduledTask] {
        dto.tasks
            .map { item in
                ScheduledTask(
                    id: item.id,
                    name: item.name ?? String(localized: "Task \(String(item.id))"),
                    action: item.action,
                    owner: item.realOwner ?? item.owner ?? "root",
                    isEnabled: item.enabled,
                    nextRun: item.enabled ? item.nextRun.flatMap(parseDSMDate) : nil
                )
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func taskRuns(_ dtos: [ScheduledTaskRunDTO]) -> [ScheduledTaskRun] {
        dtos.enumerated()
            .map { index, dto in
                ScheduledTaskRun(id: "\(index)/\(dto.start ?? "")", started: dto.start.flatMap(parseDSMDate), finished: dto.stop.flatMap(parseDSMDate), exitCode: dto.exitCode)
            }
            .sorted { ($0.started ?? .distantPast) > ($1.started ?? .distantPast) }
    }

    // MARK: Storage pools

    static func pools(_ dtos: [StorageDTO.Pool]) -> [StoragePoolInfo] {
        dtos.map { pool in
            let activity = poolActivity(step: pool.progressStep, status: pool.status)
            return StoragePoolInfo(
                id: pool.id,
                name: String(localized: "Storage Pool \(pool.number ?? pool.id)"),
                raidType: raidType(pool.deviceType),
                status: health(pool.status),
                activity: activity,
                progress: activity == nil ? nil : pool.progressPercent.flatMap { $0 >= 0 ? min(1, $0 / 100) : nil },
                remainingTime: activity == nil ? nil : pool.remainingTime.flatMap { $0 > 0 ? $0 : nil }
            )
        }
    }

    /// The step names are not documented, so this looks for the word that says what is going on.
    static func poolActivity(step: String?, status: String?) -> StoragePoolInfo.Activity? {
        func known(_ text: String) -> StoragePoolInfo.Activity? {
            if ["repair", "rebuil", "recover", "resync", "replac"].contains(where: text.contains) { return .repairing }
            if ["expand", "extend", "reshap", "resiz"].contains(where: text.contains) { return .expanding }
            if ["migrat", "convert"].contains(where: text.contains) { return .migrating }
            if ["scrub", "check", "consisten", "parity"].contains(where: text.contains) { return .checking }
            return nil
        }
        let status = status?.lowercased() ?? ""
        let step = step?.lowercased() ?? ""
        if let activity = known(status) { return activity }
        if step.isEmpty || step == "none" { return nil }
        return known(step) ?? .other
    }

    static func raidType(_ deviceType: String?) -> String? {
        guard let type = deviceType?.lowercased(), !type.isEmpty else { return nil }
        if type.hasPrefix("shr") { return type.contains("2_disk") ? "SHR-2" : "SHR" }
        if type.hasPrefix("raid_") { return "RAID \(type.dropFirst(5).uppercased())" }
        switch type {
        case "basic": return "Basic"
        case "jbod": return "JBOD"
        default: return nil
        }
    }
}
