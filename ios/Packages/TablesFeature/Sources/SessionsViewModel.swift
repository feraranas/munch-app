import Observation
import CoreKit

/// Table-sessions state for the waiter home screen.
@MainActor
@Observable
public final class SessionsViewModel {
    public private(set) var sessions: [QRSessionSummary] = []
    public private(set) var isLoading = false
    public private(set) var isCreating = false
    public var errorMessage: String?
    public var newTableNumber = ""
    public private(set) var lastCreated: QRSessionCreated?

    private let sessionsService: SessionsServicing

    public init(sessionsService: SessionsServicing) {
        self.sessionsService = sessionsService
    }

    public func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        do {
            sessions = try await sessionsService.listSessions()
        } catch {
            errorMessage = Self.message(for: error)
        }
        isLoading = false
    }

    /// Creates a QR session for a table (empty input → no table number).
    public func createSession() async {
        guard !isCreating else { return }
        isCreating = true
        errorMessage = nil
        do {
            let table = newTableNumber.trimmingCharacters(in: .whitespaces)
            let created = try await sessionsService.createSession(tableNumber: table.isEmpty ? nil : table)
            lastCreated = created
            newTableNumber = ""
            await refresh()
        } catch {
            errorMessage = Self.message(for: error)
        }
        isCreating = false
    }

    public var canSubmitCreate: Bool {
        !isCreating
    }

    static func message(for error: Error) -> String {
        if case let APIError.rejected(status) = error {
            return "Request rejected (status \(status))."
        }
        return "Network problem — check the restaurant's connection and try again."
    }
}
