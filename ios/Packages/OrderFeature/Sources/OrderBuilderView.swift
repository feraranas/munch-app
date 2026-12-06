import SwiftUI
import CoreKit
import OfflineKit

/// The waiter's order-taking screen: cached menu on the left of every
/// decision, fat targets, Send always visible. Built for one thumb at a
/// standing table.
public struct OrderBuilderView: View {
    @State private var viewModel: OrderBuilderViewModel
    @State private var isEditingNote: String?
    @State private var noteDraft = ""
    /// Called after the order reached the server, so the caller (tables
    /// screen) can refresh its live state.
    private let onOrderSent: () -> Void

    public init(
        qrSessionID: String,
        tableTitle: String,
        menuService: MenuServicing,
        cache: MenuDiskCache,
        queue: OrderSendQueue,
        onOrderSent: @escaping () -> Void
    ) {
        _viewModel = State(initialValue: OrderBuilderViewModel(
            qrSessionID: qrSessionID,
            menuService: menuService,
            cache: cache,
            queue: queue
        ))
        self.tableTitle = tableTitle
        self.onOrderSent = onOrderSent
    }

    private let tableTitle: String

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let notice = viewModel.offlineNotice {
                    banner(text: notice, color: .orange)
                }
                if let rejection = viewModel.rejectionMessage {
                    banner(text: rejection, color: .red)
                }
                menuList
                sendBar
            }
            .navigationTitle(tableTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        Task { await viewModel.loadMenu() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .task { await viewModel.loadMenu() }
            .onChange(of: viewModel.sentOrder != nil) {
                if viewModel.sentOrder != nil { onOrderSent() }
            }
            .sheet(isPresented: .init(
                get: { viewModel.pendingForcedChoices != nil },
                set: { if !$0 { viewModel.cancelForcedChoices() } }
            )) {
                forcedChoicesSheet
                    .presentationDetents([.medium])
            }
        }
    }

    /// Walks the waiter through each required group before the line lands.
    private var forcedChoicesSheet: some View {
        NavigationStack {
            Form {
                if let group = viewModel.activeForcedGroup {
                    Section("Required: \(group.name)") {
                        ForEach(group.modifiers) { modifier in
                            let isOn = viewModel.pendingForcedChoices?.chosen.contains(where: { $0.id == modifier.id }) ?? false
                            Button {
                                viewModel.toggleForcedChoice(modifier)
                            } label: {
                                HStack {
                                    Text(modifier.name)
                                        .foregroundStyle(.primary)
                                    if modifier.price > 0 {
                                        Spacer()
                                        Text(String(format: "+$%.2f", modifier.price))
                                            .font(.callout.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Choices")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { viewModel.cancelForcedChoices() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Next") { viewModel.confirmForcedGroup() }
                        .disabled(!(viewModel.pendingForcedChoices?.canConfirm(activeGroup: viewModel.activeForcedGroup) ?? false))
                }
            }
        }
    }

    private var menuList: some View {
        List {
            if viewModel.menu.isEmpty && !viewModel.isRefreshingMenu {
                ContentUnavailableView(
                    "No menu cached",
                    systemImage: "menucard",
                    description: Text("Connect to the restaurant network once to load the catalog.")
                )
            }
            ForEach(viewModel.menu) { item in
                Button {
                    viewModel.tap(itemID: item.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                            if let toppings = item.toppings, !toppings.isEmpty {
                                Text(toppings.map { $0.name }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        // Local estimate only; the server prices the real order.
                        Text(String(format: "$%.2f", item.price))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(.tint)
                    }
                }
                .accessibilityHint(
                    (item.modifierGroups ?? []).contains(where: { $0.required })
                        ? "Requires choosing options" : ""
                )
            }
            if !viewModel.lines.isEmpty {
                Section("Order") {
                    ForEach(viewModel.lines) { line in
                        lineRow(line)
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    private func lineRow(_ line: SelectedLine) -> some View {
        let itemName = viewModel.menu.first { $0.id == line.itemID }?.name ?? line.itemID
        let chosenNames = line.modifierIDs.compactMap { id in
            viewModel.menu.flatMap { $0.modifierGroups ?? [] }.flatMap { $0.modifiers }
                .first { $0.id == id }?.name
        }
        return HStack(spacing: 12) {
            Button {
                viewModel.decrement(lineID: line.lineID)
            } label: {
                Image(systemName: line.qty > 1 ? "minus.circle.fill" : "trash.circle.fill")
                    .font(.title2)
            }
            Text("\(line.qty)")
                .font(.body.weight(.semibold).monospacedDigit())
                .frame(minWidth: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(itemName)
                if !chosenNames.isEmpty {
                    Text(chosenNames.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.tint)
                }
                if !line.kitchenNote.isEmpty {
                    Text("🍳 \(line.kitchenNote)")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .italic()
                }
            }
            Spacer()
            Button {
                isEditingNote = line.lineID
            } label: {
                Image(systemName: "square.and.pencil")
                    .foregroundStyle(.secondary)
            }
        }
        .alert("Kitchen note", isPresented: .init(
            get: { isEditingNote != nil },
            set: { if !$0 { isEditingNote = nil } }
        )) {
            TextField("e.g. sin cebolla", text: $noteDraft)
            Button("Save") {
                if let id = isEditingNote {
                    viewModel.setKitchenNote(noteDraft, lineID: id)
                }
                noteDraft = ""
            }
            Button("Cancel", role: .cancel) { noteDraft = "" }
        } message: {
            Text("Sent to the kitchen with this line.")
        }
    }

    private var sendBar: some View {
        VStack(spacing: 8) {
            if !viewModel.lines.isEmpty {
                Text(String(format: "Est. $%.2f — total confirmed by the kitchen system", viewModel.localEstimate))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                Task { await viewModel.send() }
            } label: {
                HStack {
                    if viewModel.isSending {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "paperplane.fill")
                        Text("Send order")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!viewModel.canSend)
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .background(.bar)
    }

    private func banner(text: String, color: Color) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(color.opacity(0.12))
    }
}

#if DEBUG
struct PreviewMenu: MenuServicing {
    func listItems() async throws -> [MenuItemDTO] {
        [
            MenuItemDTO(id: "tacos_pastor", name: "Tacos al Pastor (3)", price: 12.99),
            MenuItemDTO(id: "agua", name: "Agua de Horchata", price: 5.00),
        ]
    }
}

struct PreviewQueue: POSOrderServicing {
    func createOrder(qrId: String, items: [SelectedItemDTO], idempotencyKey: String) async throws -> POSOrderResponse {
        POSOrderResponse(id: "o1", qrID: qrId, items: [], total: 25.98, status: "open", createdAt: 0)
    }
}

#Preview {
    OrderBuilderView(
        qrSessionID: "qr-1",
        tableTitle: "Table 4",
        menuService: PreviewMenu(),
        cache: MenuDiskCache(directory: URL(fileURLWithPath: NSTemporaryDirectory())),
        queue: OrderSendQueue(store: InMemoryOrderQueue(), sender: PreviewQueue()),
        onOrderSent: {}
    )
}
#endif
