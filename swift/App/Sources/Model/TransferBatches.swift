import Combine
import Foundation
import TesseraCore

struct TransferBatch: Identifiable, Equatable {
    let index: Int
    let count: Int
    let uri: String
    let names: [String]

    var id: Int { index }

    /// How the batch's accounts are listed: issuer and account, or whichever one is set.
    static func name(_ account: Account) -> String {
        switch (account.issuer.isEmpty, account.account.isEmpty) {
        case (false, false): return "\(account.issuer) (\(account.account))"
        case (false, true): return account.issuer
        case (true, false): return account.account
        case (true, true): return "Unnamed account"
        }
    }
}

/// Google Authenticator transfer codes for one sheet: every batch shares one
/// random batch id, and the codes are dropped when the vault locks.
@MainActor
final class TransferBatches: ObservableObject {
    @Published private(set) var batches: [TransferBatch]
    @Published private(set) var skipped: [ExportSkip]
    @Published private(set) var position = 0
    let batchID: Int32
    private var lockSubscription: AnyCancellable?

    init(accounts: [Account], batchID: Int32 = Int32.random(in: .min ... .max), center: NotificationCenter = .default) {
        self.batchID = batchID
        let (supported, unknown) = ExportSkip.withoutUnknownTypes(accounts)
        let rendered = supported.isEmpty ? nil : try? Exporters.render(.googleMigration, supported, batchID: batchID)
        var made: [TransferBatch] = []
        if case .transferCodes(let codes)? = rendered?.output {
            for (i, code) in codes.enumerated() {
                let names = ((try? Migration.parse(code.uri)) ?? []).map(TransferBatch.name)
                made.append(TransferBatch(index: i, count: codes.count, uri: code.uri, names: names))
            }
        }
        batches = made
        skipped = (rendered?.skipped ?? []).map { ExportSkip($0, format: .googleMigration) } + unknown
        lockSubscription = center.publisher(for: .tesseraVaultDidLock).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.clear() }
        }
    }

    var current: TransferBatch? { batches.indices.contains(position) ? batches[position] : nil }
    var canGoBack: Bool { position > 0 }
    var canGoForward: Bool { position + 1 < batches.count }

    func next() { if canGoForward { position += 1 } }
    func previous() { if canGoBack { position -= 1 } }

    func clear() {
        batches = []
        skipped = []
        position = 0
    }

    #if DEBUG
    func show(_ index: Int) { position = max(0, min(index, batches.count - 1)) }
    #endif
}
