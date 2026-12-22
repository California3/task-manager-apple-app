import Foundation

extension CloudServerProfile {
    var bridgeIdentity: BridgeRouteIdentity {
        .init(serverID: resolvedServerUUID, credentialScope: credentialScope)
    }
}
