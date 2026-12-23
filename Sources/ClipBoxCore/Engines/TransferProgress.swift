import Foundation

public struct TransferProgress: Equatable, Sendable {
    public enum Phase: Sendable, Equatable {
        case receiving
        /// Merging separate video and audio, or another step after the last byte arrived.
        case processing
    }

    public let phase: Phase
    /// Progress of the stream being received. A video and its audio arrive one after the other.
    public let fraction: Double?
    public let receivedBytes: Int64?

    public init(phase: Phase, fraction: Double? = nil, receivedBytes: Int64? = nil) {
        self.phase = phase
        self.fraction = fraction.map { min(1, max(0, $0)) }
        self.receivedBytes = receivedBytes
    }
}

public typealias TransferProgressHandler = @Sendable (TransferProgress) -> Void
