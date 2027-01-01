import Foundation

public protocol SyncableRecord: Equatable, Sendable {
    var recordID: String {
        get
    }
    func merged(with other: Self) -> Self
}

public protocol FeatureReducer {
    associatedtype State: Equatable
    associatedtype Action

    static func reduce(_ state: inout State, action: Action)
}

public protocol ThrowingFeatureReducer {
    associatedtype State: Equatable
    associatedtype Action

    static func reduce(_ state: inout State, action: Action) throws
}
