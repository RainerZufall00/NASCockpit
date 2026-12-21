import Foundation
import Domain

// Container Manager beyond start and stop: details, images, networks. UNVERIFIED on the developer's own NAS;
// parameters follow open-source clients tested with Container Manager 24 on DSM 7.4.

extension DSMEndpoints.Docker {
    static let imageAPI = "SYNO.Docker.Image"
    static let networkAPI = "SYNO.Docker.Network"

    static func details(_ name: String) -> DSMEndpoint<ContainerDetailsDTO> {
        DSMEndpoint(api: containerAPI, method: "get", versions: 1...1, params: ["name": DSMEndpoints.jsonString(name)], timeout: 20)
    }

    static var images: DSMEndpoint<ImageListDTO> {
        DSMEndpoint(api: imageAPI, method: "list", versions: 1...1, params: ["limit": "-1", "offset": "0", "show_dsm": "false"], timeout: 30)
    }

    static func startPull(_ repository: String, tag: String) -> DSMEndpoint<TaskStartDTO> {
        DSMEndpoint(api: imageAPI, method: "pull_start", versions: 1...1, params: [
            "repository": DSMEndpoints.jsonString(repository), "tag": DSMEndpoints.jsonString(tag),
        ], isWrite: true, timeout: 60)
    }

    static func pullStatus(task: String) -> DSMEndpoint<TaskStatusDTO> {
        DSMEndpoint(api: imageAPI, method: "pull_status", versions: 1...1, params: ["task_id": DSMEndpoints.jsonString(task)], timeout: 20)
    }

    static func deleteImage(_ repository: String, tag: String) -> DSMEndpoint<EmptyResponse> {
        let image = #"[{"repository":\#(DSMEndpoints.jsonString(repository)),"tags":\#(DSMEndpoints.jsonArray([tag]))}]"#
        return DSMEndpoint(api: imageAPI, method: "delete", versions: 1...1, params: ["images": image], isWrite: true, timeout: 120)
    }

    static var networks: DSMEndpoint<NetworkListDTO> {
        DSMEndpoint(api: networkAPI, method: "list", versions: 1...1, timeout: 20)
    }
}

/// `details` is the output of `docker inspect`.
struct ContainerDetailsDTO: Decodable, Sendable {
    struct Mount: Decodable, Sendable {
        let source: String
        let destination: String
        let writable: Bool

        private enum CodingKeys: String, CodingKey { case Source, Name, Destination, RW }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // Named volumes: the name says more than the path below @docker.
            source = c.lossyString(.Name) ?? c.lossyString(.Source) ?? ""
            destination = c.lossyString(.Destination) ?? ""
            writable = c.lossyBool(.RW) ?? true
        }
    }

    struct Binding: Decodable, Sendable {
        let address: String?
        let port: String?

        private enum CodingKeys: String, CodingKey { case HostIp, HostPort }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            address = c.lossyString(.HostIp)
            port = c.lossyString(.HostPort)
        }
    }

    struct Network: Decodable, Sendable {
        let address: String?

        private enum CodingKeys: String, CodingKey { case IPAddress }

        init(from decoder: any Decoder) throws {
            address = try decoder.container(keyedBy: CodingKeys.self).lossyString(.IPAddress)
        }
    }

    let environment: [String]
    let exposedPorts: [String]
    let bindings: [String: [Binding]]
    let mounts: [Mount]
    let networks: [String: Network]
    let restartPolicy: String?
    let health: String?
    let restartCount: Int?
    let created: String?

    init(from decoder: any Decoder) throws {
        let root = try decoder.container(keyedBy: AnyKey.self)
        let c = try root.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("details"))
        func nested(_ key: String, in container: KeyedDecodingContainer<AnyKey>?) -> KeyedDecodingContainer<AnyKey>? {
            try? container?.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey(key))
        }
        let config = nested("Config", in: c)
        let host = nested("HostConfig", in: c)
        environment = config?.lossyArray(String.self, AnyKey("Env")) ?? []
        exposedPorts = nested("ExposedPorts", in: config)?.allKeys.map(\.stringValue) ?? []
        let ports = nested("PortBindings", in: host)
        bindings = Dictionary(uniqueKeysWithValues: (ports?.allKeys ?? []).map { ($0.stringValue, ports?.lossyArray(Binding.self, $0) ?? []) })
        mounts = c.lossyArray(Mount.self, AnyKey("Mounts"))
        networks = (try? nested("NetworkSettings", in: c)?.decode([String: Network].self, forKey: AnyKey("Networks"))) ?? [:]
        restartPolicy = nested("RestartPolicy", in: host)?.lossyString(AnyKey("Name"))
        health = nested("Health", in: nested("State", in: c))?.lossyString(AnyKey("Status"))
        restartCount = c.lossyInt(AnyKey("RestartCount"))
        created = c.lossyString(AnyKey("Created"))
    }
}

struct ImageListDTO: Decodable, Sendable {
    struct Image: Decodable, Sendable {
        let repository: String
        let tags: [String]
        let size: Int64?
        let created: Double?
        let upgradable: Bool

        private enum CodingKeys: String, CodingKey { case repository, tags, size, virtual_size, created, upgradable }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            repository = c.lossyString(.repository) ?? ""
            tags = c.lossyArray(String.self, .tags)
            size = c.lossyInt64(.size) ?? c.lossyInt64(.virtual_size)
            created = c.lossyDouble(.created)
            upgradable = c.lossyBool(.upgradable) ?? false
        }
    }

    let images: [Image]

    private enum CodingKeys: String, CodingKey { case images }

    init(from decoder: any Decoder) throws {
        images = try decoder.container(keyedBy: CodingKeys.self).lossyArray(Image.self, .images)
    }
}

struct NetworkListDTO: Decodable, Sendable {
    struct Network: Decodable, Sendable {
        let id: String
        let name: String
        let driver: String?
        let subnet: String?
        let gateway: String?
        let containers: [String]

        private enum CodingKeys: String, CodingKey { case id, name, driver, subnet, gateway, containers }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = c.lossyString(.name) ?? ""
            id = c.lossyString(.id) ?? name
            driver = c.lossyString(.driver)
            subnet = c.lossyString(.subnet)
            gateway = c.lossyString(.gateway)
            containers = c.lossyArray(String.self, .containers)
        }
    }

    let networks: [Network]

    private enum CodingKeys: String, CodingKey { case network }

    init(from decoder: any Decoder) throws {
        networks = try decoder.container(keyedBy: CodingKeys.self).lossyArray(Network.self, .network)
    }
}

extension DSMMapping {
    static func containerDetails(_ dto: ContainerDetailsDTO) -> ContainerDetails {
        var ports: [ContainerDetails.Port] = []
        for (port, bindings) in dto.bindings {
            for binding in bindings {
                let hostPort = binding.port ?? "?"
                // An empty address or 0.0.0.0 means every interface of the NAS.
                let address = binding.address.flatMap { $0.isEmpty || $0 == "0.0.0.0" || $0 == "::" ? nil : $0 }
                ports.append(.init(container: port, host: address.map { "\($0):\(hostPort)" } ?? hostPort))
            }
        }
        for port in dto.exposedPorts where dto.bindings[port]?.isEmpty ?? true {
            ports.append(.init(container: port, host: nil))
        }
        return ContainerDetails(
            ports: ports.sorted { $0.container.localizedStandardCompare($1.container) == .orderedAscending },
            mounts: dto.mounts
                .map { .init(source: $0.source, destination: $0.destination, isReadOnly: !$0.writable) }
                .sorted { $0.destination < $1.destination },
            environment: dto.environment
                .map { entry in
                    let parts = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    return .init(name: String(parts[0]), value: parts.count > 1 ? String(parts[1]) : "")
                }
                .sorted { $0.name < $1.name },
            networks: dto.networks
                .map { .init(name: $0.key, address: $0.value.address.flatMap { $0.isEmpty ? nil : $0 }) }
                .sorted { $0.name < $1.name },
            restartPolicy: dto.restartPolicy.flatMap { $0.isEmpty ? nil : $0 },
            health: dto.health.flatMap { $0.isEmpty || $0 == "none" ? nil : $0 },
            restartCount: dto.restartCount,
            created: dto.created.flatMap(parseDockerDate)
        )
    }

    static func images(_ dto: ImageListDTO, containers: [ContainerItem]) -> [ContainerImage] {
        /// "nginx", "nginx:latest" and "docker.io/library/nginx" are the same image.
        func short(_ repository: String) -> String {
            for prefix in ["docker.io/library/", "docker.io/", "library/"] where repository.hasPrefix(prefix) {
                return String(repository.dropFirst(prefix.count))
            }
            return repository
        }
        func users(of repository: String, tag: String) -> [String] {
            containers.filter { container in
                guard let name = container.image else { return false }
                // Pinned by digest: no tag to compare, so every tag of the repository counts as in use.
                if let at = name.firstIndex(of: "@") {
                    let pinned = String(name[..<at])
                    return short(ContainerImage.parse(pinned)?.repository ?? pinned) == short(repository)
                }
                guard let parsed = ContainerImage.parse(name) else { return false }
                return short(parsed.repository) == short(repository) && parsed.tag == tag
            }
            .map(\.name).sorted()
        }
        return dto.images
            .flatMap { image in
                image.tags.filter { $0 != "<none>" && !image.repository.isEmpty }.map { tag in
                    ContainerImage(
                        repository: image.repository,
                        tag: tag,
                        sizeBytes: image.size,
                        created: image.created.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil },
                        hasUpdate: image.upgradable,
                        usedBy: users(of: image.repository, tag: tag)
                    )
                }
            }
            .sorted { $0.reference.localizedStandardCompare($1.reference) == .orderedAscending }
    }

    static func networks(_ dto: NetworkListDTO) -> [ContainerNetwork] {
        func filled(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
        return dto.networks
            .map { ContainerNetwork(id: $0.id, name: $0.name, driver: filled($0.driver), subnet: filled($0.subnet), gateway: filled($0.gateway), containerNames: $0.containers.sorted()) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
