import Foundation
import ViyProtocol

/// Elements of the guest's interface. The guest does the work; here requests are checked and put in order.
enum ElementMethods {
    @MainActor static func elements(_ params: JSONValue, _ host: VMHost) async throws -> JSONValue {
        let r: ElementsRequest = try decode(params)
        return try JSONValue(encoding: await host.elements(r))
    }

    @MainActor static func act(_ params: JSONValue, _ host: VMHost) async throws -> JSONValue {
        let r: ElementActionRequest = try decode(params)
        // Waits for its turn, so that it never lands in the middle of a click or of typed text.
        return try await host.inOrder {
            await HitLog.current?.ref(r.ref, host)
            return try await host.guest.call(.session, "element.act", JSONValue(encoding: r), timeout: 10)
        }
    }

    static func decode<T: Decodable>(_ params: JSONValue) throws -> T {
        do { return try params.decode() } catch let e as DecodingError {
            throw ViyError(.badRequest, "Bad parameters: \(e)", hint: "Actions: \(ElementAction.allCases.map(\.rawValue).joined(separator: ", ")). Scopes: \(ElementsRequest.Scope.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
    }
}
