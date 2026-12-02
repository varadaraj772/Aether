import Foundation

actor BackendRouter {
    static let shared = BackendRouter()

    private(set) var useMultimodal: Bool

    init() {
        self.useMultimodal = UserDefaults.standard.bool(forKey: "useMultimodalBackend")
            && BackendLocator.isMultimodalVenvInstalled
    }

    func setUseMultimodal(_ enabled: Bool) async {
        guard enabled != useMultimodal else { return }
        if enabled {
            await NativeBackend.shared.stop()
        } else {
            await BackendClient.shared.stop()
        }
        useMultimodal = enabled
    }

    func startIfNeeded() async throws {
        if useMultimodal {
            try await BackendClient.shared.startIfNeeded()
        } else {
            try await NativeBackend.shared.startIfNeeded()
        }
    }

    func stop() async {
        await NativeBackend.shared.stop()
        await BackendClient.shared.stop()
    }

    func request<T: Decodable>(_ cmd: String, args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        if useMultimodal {
            return try await BackendClient.shared.request(cmd, args: args, as: type)
        }
        return try await NativeBackend.shared.request(cmd, args: args, as: type)
    }

    func requestRaw<T: Decodable>(_ cmd: String, args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        if useMultimodal {
            return try await BackendClient.shared.requestRaw(cmd, args: args)
        }
        return try await NativeBackend.shared.requestRaw(cmd, args: args, as: type)
    }

    func requestValue<T: Decodable>(_ cmd: String, args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        if useMultimodal {
            return try await BackendClient.shared.requestValue(cmd, args: args)
        }
        return try await NativeBackend.shared.requestValue(cmd, args: args, as: type)
    }

    func requestVoid(_ cmd: String, args: [String: Any] = [:]) async throws {
        if useMultimodal {
            try await BackendClient.shared.requestVoid(cmd, args: args)
        } else {
            try await NativeBackend.shared.requestVoid(cmd, args: args)
        }
    }
}
