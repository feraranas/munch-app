import SwiftUI
import CoreKit
import OfflineKit
import OrderFeature
import UIKit

/// Waiter home: table sessions with live QR creation (phase 2).
public struct SessionsView: View {
    @State private var viewModel: SessionsViewModel
    @State private var isShowingCreate = false
    /// Table the waiter tapped to take an order (navigation destination).
    @State private var orderTarget: OrderTarget?

    /// What the builder needs for a table tap. Injected from the app's
    /// composition root — this view never constructs clients itself.
    public struct OrderTarget: Hashable, Sendable {
        public let sessionID: String
        public let title: String

        public init(sessionID: String, title: String) {
            self.sessionID = sessionID
            self.title = title
        }
    }

    private let menuService: MenuServicing
    private let menuCache: MenuDiskCache
    private let orderQueue: OrderSendQueue
    /// Clears the stored session and flips the root back to login
    /// (invalid JWT, shift end, restaurant switch).
    private let onSignOut: () -> Void

    public init(
        sessionsService: SessionsServicing,
        menuService: MenuServicing,
        menuCache: MenuDiskCache,
        orderQueue: OrderSendQueue,
        onSignOut: @escaping () -> Void
    ) {
        _viewModel = State(initialValue: SessionsViewModel(sessionsService: sessionsService))
        self.menuService = menuService
        self.menuCache = menuCache
        self.orderQueue = orderQueue
        self.onSignOut = onSignOut
    }

    public var body: some View {
        NavigationStack {
            Group {
                if viewModel.sessions.isEmpty && !viewModel.isLoading {
                    ContentUnavailableView(
                        "No tables yet",
                        systemImage: "qrcode",
                        description: Text("Create a QR session to put a table online.")
                    )
                } else {
                    sessionsList
                }
            }
            .navigationTitle("Tables")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isShowingCreate = true
                    } label: {
                        Label("New table", systemImage: "plus")
                    }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        Task { await viewModel.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        onSignOut()
                    } label: {
                        Label("Sign out", systemImage: "person.crop.circle.badge.xmark")
                    }
                }
            }
            .refreshable { await viewModel.refresh() }
            .task { await viewModel.refresh() }
            .sheet(isPresented: $isShowingCreate) {
                createSheet
            }
            .alert(
                "Error",
                isPresented: .init(
                    get: { viewModel.errorMessage != nil },
                    set: { if !$0 { viewModel.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
    }

    private var sessionsList: some View {
        List {
            ForEach(viewModel.sessions, id: \.id) { session in
                Button {
                    orderTarget = OrderTarget(
                        sessionID: session.id,
                        title: session.tableNumber.map { "Table \($0)" } ?? "Table \(session.id.prefix(8))"
                    )
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.tableNumber.map { "Table \($0)" } ?? "Table \(session.id.prefix(8))")
                            .font(.headline)
                        HStack(spacing: 8) {
                            Text(session.id.prefix(8))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            if session.hasOrder {
                                Label(
                                    session.order.map { String(format: "$%.2f", $0.total) } ?? "Active order",
                                    systemImage: "checklist"
                                )
                                .font(.caption)
                                .foregroundStyle(.orange)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .listStyle(.plain)
        .navigationDestination(item: $orderTarget) { target in
            OrderBuilderView(
                qrSessionID: target.sessionID,
                tableTitle: target.title,
                menuService: menuService,
                cache: menuCache,
                queue: orderQueue,
                onOrderSent: {
                    Task { await viewModel.refresh() }
                }
            )
        }
    }

    private var createSheet: some View {
        NavigationStack {
            Form {
                Section("New table session") {
                    TextField("Table number (optional)", text: $viewModel.newTableNumber)
                        .textInputAutocapitalization(.never)
                    Button {
                        Task { await viewModel.createSession() }
                    } label: {
                        if viewModel.isCreating {
                            ProgressView()
                        } else {
                            Text("Create QR session")
                        }
                    }
                    .disabled(!viewModel.canSubmitCreate)
                }
                if let created = viewModel.lastCreated {
                    Section("QR for this table") {
                        if let image = Self.decodeQRImage(from: created.qrCodeUrl) {
                            Image(uiImage: image)
                                .resizable()
                                .interpolation(.none)
                                .scaledToFit()
                                .frame(width: 200, height: 200)
                                .frame(maxWidth: .infinity)
                        }
                        Text(created.checkUrl)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("New session")
            .navigationBarTitleDisplayMode(.inline)
            .presentationDetents([.medium, .large])
        }
    }

    /// The backend returns QR images as `data:image/png;base64,...` URLs.
    static func decodeQRImage(from dataURL: String) -> UIImage? {
        guard let commaIndex = dataURL.firstIndex(of: ","),
              dataURL.hasPrefix("data:image/png;base64,")
        else { return nil }
        let base64 = String(dataURL[dataURL.index(after: commaIndex)...])
        guard let data = Data(base64Encoded: base64) else { return nil }
        return UIImage(data: data)
    }
}

#if DEBUG
struct PreviewSessions: SessionsServicing {
    func listSessions() async throws -> [QRSessionSummary] {
        []
    }
    func createSession(tableNumber: String?) async throws -> QRSessionCreated {
        QRSessionCreated(qrCodeUrl: "", qrId: "x", checkUrl: "https://munch.example/check/x", tableNumber: tableNumber)
    }
}

#Preview {
    SessionsView(
        sessionsService: PreviewSessions(),
        menuService: PreviewSessionsMenu(),
        menuCache: MenuDiskCache(directory: URL(fileURLWithPath: NSTemporaryDirectory())),
        orderQueue: OrderSendQueue(store: InMemoryOrderQueue(), sender: PreviewSessionsPOS()),
        onSignOut: {}
    )
}
struct PreviewSessionsMenu: MenuServicing {
    func listItems() async throws -> [MenuItemDTO] {
        [MenuItemDTO(id: "tacos_pastor", name: "Tacos al Pastor (3)", price: 12.99)]
    }
}

struct PreviewSessionsPOS: POSOrderServicing {
    func createOrder(qrId: String, items: [SelectedItemDTO], idempotencyKey: String) async throws -> POSOrderResponse {
        POSOrderResponse(id: "o1", qrID: qrId, items: [], total: 12.99, status: "open", createdAt: 0)
    }
}

#endif
