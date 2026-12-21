import Foundation
import AppKit
import SwiftUI
import TesseraCore

struct AccountReveal: Equatable {
    let ids: [String]
    let token = UUID()
}

extension AppModel {
    static let hideCodesPrefKey = "tessera.hideCodes"

    func reveal(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        revealRequest = AccountReveal(ids: ids)
    }

    /// The account's raw secret as a base32 setup key (what you type into another
    /// app's manual-entry screen), or nil for a type this version does not support.
    func secretBase32(for account: Account) -> String? {
        account.type.isRecognized ? Base32.encodeNoPad(account.secret) : nil
    }

    // MARK: Account operations

    func addAccount(_ account: Account) {
        guard admitsAccountChange() else { return }
        let a = stamped(account)
        mutate { $0.append(a) }
    }

    /// Add one account from manually typed fields (the "setup key" path). The
    /// secret is base32 as shown by the service. Validates and rejects duplicates.
    @discardableResult
    func addManual(type: OTPType, issuer: String, account: String, secretBase32: String,
                   algorithm: String, digits: Int, period: Int, counter: Int64) -> Bool {
        var entered: Merge.ContentKey?
        do {
            try checkAccountChange()
            // Strict decode (spec base32 rules); accepts case, spaces, dashes.
            let secret: Data
            do { secret = try Base32.decode(secretBase32) }
            catch { throw AccountEntryError.invalidSetupKey }
            var a = Account(id: "", type: type,
                            issuer: issuer.trimmingCharacters(in: .whitespaces),
                            account: account.trimmingCharacters(in: .whitespaces),
                            secret: secret, algorithm: algorithm, digits: digits, period: period)
            if type == .hotp { a.counter = counter }
            a = stamped(a)
            try a.validate()
            let key = DuplicateKeys.key(a), added = a
            entered = key
            let commit = try stage { accounts in
                if DuplicateKeys.live(in: accounts).contains(key) { throw AccountEntryError.duplicate }
                accounts.append(added)
            }
            errorMessage = nil
            let generation = lockGeneration, message = UserMessage.added(a)
            Task { [weak self] in
                guard case .committed = await commit.value, let self,
                      generation == self.lockGeneration, !self.isLocked else { return }
                self.present(.info(message))
                self.reveal([added.id])
            }
            return true
        } catch {
            if case AccountEntryError.duplicate = error, let entered,
               let existing = accounts.first(where: { DuplicateKeys.key($0) == entered }) {
                errorMessage = UserMessage.alreadyInVault(existing)
                reveal([existing.id])
                return false
            }
            errorMessage = UserMessage.textUnlessCancelled(for: error, context: .add)
            return false
        }
    }

    /// Moves live accounts that duplicate another (same type, issuer, account,
    /// secret) to the Trash, keeping the first, and offers Undo. Only accounts
    /// that are still later copies when the change is saved move. Returns the
    /// number moved.
    func removeDuplicates(undoManager: UndoManager? = nil) throws -> Int {
        let redundant = duplicatesToRemove
        guard !redundant.isEmpty else { return 0 }
        try checkAccountChange()
        let confirmed = Set(redundant.map(\.id)), stamp = Int64(Date().timeIntervalSince1970)
        try stage { accounts in
            let still = DuplicateScan.redundant(in: Account.live(accounts), key: DuplicateKeys.key).map(\.id)
            VaultEdit.trash(confirmed.intersection(still), at: stamp, in: &accounts)
        }
        offerTrashUndo(UserMessage.movedDuplicatesToTrash(redundant.count), names: redundant.map(\.displayName),
                       stamps: confirmed.stamped(stamp), undoManager: undoManager)
        return redundant.count
    }

    /// Saves a list drag of `ids` to `toOffset` inside the section showing `section`.
    func move(_ ids: [String], toOffset: Int, section: [String]) {
        reorder { ManualOrder.move(ids, toOffset: toOffset, section: section, in: &$0) }
    }

    /// Moves the live accounts among `ids` `delta` steps within their group.
    func move(_ ids: Set<String>, by delta: Int) {
        reorder { ManualOrder.move(ids, by: delta, in: &$0) }
    }

    var hasManualOrder: Bool { accounts.contains { $0.order > 0 } }

    /// Clears the manual order of every live account and offers Undo, which
    /// puts back the positions of accounts that have not been placed since.
    func sortAutomatically(undoManager: UndoManager? = nil) {
        var cleared = vaultAccounts
        let previous = ManualOrder.clear(in: &cleared)
        guard !previous.isEmpty, admitsAccountChange(), mutate({ _ = ManualOrder.clear(in: &$0) }) else { return }
        offerUndo(UserMessage.clearedManualOrder, actionName: UserMessage.sortAutomaticallyUndoName,
                  undoManager: undoManager) { [weak self] in
            self?.stageReporting({ accounts in
                let before = accounts
                ManualOrder.reapply(previous, in: &accounts)
                if accounts == before { throw TrashError.undoOrderStale }
            }, done: UserMessage.restoredManualOrder)
        }
    }

    private func reorder(_ change: @escaping @Sendable (inout [Account]) -> Void) {
        guard listSort.allowsReorder else { return }
        var next = vaultAccounts
        change(&next)
        guard next != vaultAccounts, admitsAccountChange() else { return }
        mutate { change(&$0) }
    }

    /// The cleartext otpauth:// URI for an account (for QR export / move to phone),
    /// or nil for a type this version does not support.
    func otpauthURI(for account: Account) -> String? { try? OTPAuth.format(account) }

    func dedupeKey(_ a: Account) -> Merge.ContentKey { DuplicateKeys.key(a) }

    func togglePin(_ account: Account) {
        setPinned(!account.pinned, ids: [account.id])
    }

    /// Assign an account to a folder. Passing "" removes it from its folder.
    /// Folders exist exactly as long as an account references them.
    func setFolder(_ account: Account, to folder: String) {
        setFolder(ids: [account.id], to: folder)
    }

    func setFolder(ids: Set<String>, to folder: String) {
        let name = folder.trimmingCharacters(in: .whitespaces)
        let from = ids.count == 1 ? accounts.first { ids.contains($0.id) }?.folder ?? "" : ""
        bulkEdit { VaultEdit.setFolder(name, ids: ids, in: &$0, at: $1) } notice: { n in
            let subject = self.subject(count: n, ids: ids)
            if !name.isEmpty { return "Moved \(subject) to \(name)" }
            return from.isEmpty ? "Removed \(subject) from their folders" : "Removed \(subject) from \(from)"
        }
    }

    func setPinned(_ pinned: Bool, ids: Set<String>) {
        bulkEdit { VaultEdit.setPinned(pinned, ids: ids, in: &$0, at: $1) } notice: { n in
            pinned ? "Pinned \(self.subject(count: n, ids: ids))" : "Unpinned \(self.subject(count: n, ids: ids))"
        }
    }

    func addTag(_ raw: String, ids: Set<String>) {
        guard let tag = VaultEdit.normalizedTag(raw) else { return }
        bulkEdit { VaultEdit.addTag(tag, ids: ids, in: &$0, at: $1) } notice: { n in
            "Added #\(tag) to \(self.subject(count: n, ids: ids))"
        }
    }

    func removeTag(_ tag: String, ids: Set<String>) {
        bulkEdit { VaultEdit.removeTag(tag, ids: ids, in: &$0, at: $1) } notice: { n in
            "Removed #\(tag) from \(self.subject(count: n, ids: ids))"
        }
    }

    func renameFolder(_ old: String, to new: String) {
        let name = new.trimmingCharacters(in: .whitespaces)
        bulkEdit { VaultEdit.renameFolder(old, to: name, in: &$0, at: $1) } notice: { _ in
            "Renamed \(old) to \(name)"
        }
    }

    /// Takes every account out of the folder and offers Undo, which puts the
    /// folder back on the accounts no one changed since.
    func removeFolder(_ name: String, undoManager: UndoManager? = nil) {
        let stamp = Int64(Date().timeIntervalSince1970)
        let ids = Set(vaultAccounts.filter { $0.folder == name }.map(\.id))
        guard !name.isEmpty, !ids.isEmpty, admitsAccountChange(),
              mutate({ VaultEdit.removeFolder(name, in: &$0, at: stamp) }) else { return }
        offerUndo(UserMessage.removedFolder(name), actionName: UserMessage.removeFolderUndoName,
                  undoManager: undoManager) { [weak self] in
            self?.undoRemoveFolder(name, ids: ids, removedAt: stamp)
        }
    }

    private func undoRemoveFolder(_ name: String, ids: Set<String>, removedAt: Int64) {
        let stamp = Int64(Date().timeIntervalSince1970)
        stageReporting({ accounts in
            if VaultEdit.restoreFolder(name, ids: ids, removedAt: removedAt, in: &accounts, at: stamp) == 0 {
                throw TrashError.undoFolderStale(name)
            }
        }, done: UserMessage.restoredFolder(name))
    }

    var allTags: [String] { VaultList.tags(in: accounts) }

    @discardableResult
    func renameTag(_ old: String, to raw: String, undoManager: UndoManager? = nil) -> String? {
        guard let new = VaultEdit.normalizedTag(raw), new != old else { return nil }
        let text = allTags.contains(new) ? UserMessage.mergedTag(old, into: new) : UserMessage.renamedTag(old, to: new)
        let renamed = editTagEverywhere(old, notice: text, actionName: UserMessage.renameTagUndoName,
                                        undoManager: undoManager) {
            VaultEdit.renameTag(old, to: new, in: &$0, at: $1)
        }
        return renamed ? new : nil
    }

    func removeTagEverywhere(_ tag: String, undoManager: UndoManager? = nil) {
        editTagEverywhere(tag, notice: UserMessage.removedTag(tag), actionName: UserMessage.removeTagUndoName,
                          undoManager: undoManager) {
            VaultEdit.removeTagEverywhere(tag, in: &$0, at: $1)
        }
    }

    @discardableResult
    private func editTagEverywhere(_ tag: String, notice text: String, actionName: String, undoManager: UndoManager?,
                                   _ change: @escaping @Sendable (inout [Account], Int64) -> Int) -> Bool {
        let stamp = Int64(Date().timeIntervalSince1970)
        var probe = vaultAccounts
        guard change(&probe, stamp) > 0 else { return false }
        let edits = VaultEdit.tagEdits(from: vaultAccounts, to: probe)
        guard admitsAccountChange(), mutate({ _ = change(&$0, stamp) }) else { return false }
        offerUndo(text, actionName: actionName, undoManager: undoManager) { [weak self] in
            self?.undoTagEdit(tag, edits: edits, changedAt: stamp)
        }
        return true
    }

    private func undoTagEdit(_ tag: String, edits: [String: VaultEdit.TagEdit], changedAt: Int64) {
        let stamp = Int64(Date().timeIntervalSince1970)
        stageReporting({ accounts in
            if VaultEdit.restoreTags(edits, changedAt: changedAt, in: &accounts, at: stamp) == 0 {
                throw TrashError.undoTagStale(tag)
            }
        }, done: UserMessage.restoredTag(tag))
    }

    private func bulkEdit(_ change: @escaping @Sendable (inout [Account], Int64) -> Int,
                          notice text: (Int) -> String) {
        let stamp = Int64(Date().timeIntervalSince1970)
        var probe = vaultAccounts
        let changed = change(&probe, stamp)
        guard changed > 0, admitsAccountChange(), mutate({ _ = change(&$0, stamp) }) else { return }
        present(.info(text(changed)))
    }

    private func subject(count: Int, ids: Set<String>) -> String {
        if ids.count == 1, let a = accounts.first(where: { ids.contains($0.id) }) { return a.displayName }
        return count == 1 ? "1 account" : "\(count) accounts"
    }

    /// Set an account's handle (alias) from the edit view. Applies the same
    /// charset and vault-uniqueness rules as auto-assignment; returns nil on
    /// success or a factual reason the edit was rejected. The freed old value
    /// becomes available to future auto-assignment.
    func setHandle(_ account: Account, to raw: String) -> String? {
        let h = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if h == account.handle { return nil }
        guard Handles.isValid(h) else {
            return "Aliases are 1-12 characters: a lowercase letter first, then letters or digits."
        }
        if let other = vaultAccounts.first(where: { $0.id != account.id && $0.handle == h }) {
            return "\(h) is already used by \(other.displayName)."
        }
        guard accounts.contains(where: { $0.id == account.id }) else { return nil }
        let id = account.id, stamp = Int64(Date().timeIntervalSince1970)
        do {
            try checkAccountChange()
            try stage { accounts in
                guard let i = accounts.firstIndex(where: { $0.id == id }) else { return }
                accounts[i].handle = h
                accounts[i].updatedAt = stamp
            }
        } catch { return UserMessage.textUnlessCancelled(for: error, context: .save) }
        return nil
    }

    /// Apply the edit sheet's fields (issuer, account label, handle, folder) in a
    /// single persist. Returns nil on success or a factual reason to show inline.
    /// The handle keeps the same charset + vault-uniqueness rules as auto-assign;
    /// crypto parameters (type, algorithm, digits, period) are never editable:
    /// changing them would silently break the codes.
    func applyEdit(_ account: Account, issuer: String, accountLabel: String,
                   handle rawHandle: String, folder rawFolder: String) -> String? {
        let iss = issuer.trimmingCharacters(in: .whitespaces)
        let acct = accountLabel.trimmingCharacters(in: .whitespaces)
        if iss.isEmpty && acct.isEmpty {
            return "Give the account an issuer or a name."
        }
        let h = rawHandle.trimmingCharacters(in: .whitespaces).lowercased()
        guard Handles.isValid(h) else {
            return "Aliases are 1-12 characters: a lowercase letter first, then letters or digits."
        }
        if let other = vaultAccounts.first(where: { $0.id != account.id && $0.handle == h }) {
            return "\(h) is already used by \(other.displayName)."
        }
        let fold = rawFolder.trimmingCharacters(in: .whitespaces)
        guard accounts.contains(where: { $0.id == account.id }) else { return nil }
        let id = account.id, stamp = Int64(Date().timeIntervalSince1970)
        do {
            try checkAccountChange()
            try stage { accounts in
                guard let i = accounts.firstIndex(where: { $0.id == id }) else { return }
                accounts[i].issuer = iss
                accounts[i].account = acct
                accounts[i].handle = h
                accounts[i].folder = fold
                accounts[i].updatedAt = stamp
            }
        } catch { return UserMessage.textUnlessCancelled(for: error, context: .save) }
        return nil
    }

    func announce(_ text: String) {
        present(.info(text))
    }

    /// The account's current code. Memoized per period slot: a 1 Hz tick
    /// re-renders the row but recomputes the HMAC only when the slot (or the
    /// account) actually changed.
    func code(for account: Account, at time: Date) -> String {
        memoizedCode(account, key: account.id, at: time)
    }

    func nextCode(for account: Account, at time: Date) -> String {
        guard CodeTiming.isTimeBased(account) else { return "" }
        return memoizedCode(account, key: account.id + "\u{0}next", at: CodeTiming.windowEnd(account, at: time))
    }

    func remaining(for account: Account, at time: Date) -> Int {
        CodeTiming.remaining(account, at: time)
    }

    private func memoizedCode(_ account: Account, key: String, at time: Date) -> String {
        let slot = periodSlot(account, at: time)
        if let hit = codeCache[key], hit.slot == slot, hit.updatedAt == account.updatedAt {
            return hit.code
        }
        let code = (try? OTP.code(for: account, at: time)) ?? "------"
        codeCache[key] = (slot, account.updatedAt, code)
        return code
    }

    /// The value a code is a pure function of: the counter for HOTP, the time
    /// window otherwise (Steam is always a 30s window).
    private func periodSlot(_ a: Account, at time: Date) -> Int64 {
        switch a.type {
        case .hotp: return a.counter
        case .steam: return Int64(time.timeIntervalSince1970) / 30
        case .totp: return Int64(time.timeIntervalSince1970) / Int64(max(a.period, 1))
        case .unrecognized: return 0
        }
    }
}

extension VaultPersisting {
    @discardableResult
    func advanceHOTP(_ account: Account,
                     to pasteboard: any SecretPasteboard = NSPasteboard.general) -> Task<Bool, Never>? {
        guard account.type == .hotp else { return nil }
        let id = account.id, name = account.displayName, stamp = Int64(Date().timeIntervalSince1970)
        let commit: Task<CommitOutcome, Never>
        do {
            try checkAccountChange()
            commit = try stage({ accounts in
                guard let i = accounts.firstIndex(where: { $0.id == id }) else { return }
                accounts[i].counter = try Account.nextCounter(after: accounts[i].counter)
                accounts[i].updatedAt = stamp
            }, showsBeforeCommit: false)
        } catch {
            reportFailure(error)
            return nil
        }
        let generation = lockGeneration
        return Task { @MainActor in
            guard case .committed(let committed) = await commit.value, generation == self.lockGeneration,
                  let fresh = committed.accounts.first(where: { $0.id == id }) else { return false }
            if let i = self.vaultAccounts.firstIndex(where: { $0.id == id }),
               self.vaultAccounts[i].counter < fresh.counter {
                self.vaultAccounts[i].counter = fresh.counter
                self.vaultAccounts[i].updatedAt = fresh.updatedAt
            }
            guard let code = try? OTP.code(for: fresh, at: Date()) else { return false }
            guard self.copyToPasteboard(code, kind: .code, to: pasteboard) else {
                self.present(.failure(UserMessage.copyFailed), source: .action)
                return false
            }
            self.announce("Copied \(name)")
            return true
        }
    }

    @discardableResult
    func copyCode(_ account: Account, at time: Date,
                  to pasteboard: any SecretPasteboard = NSPasteboard.general) -> String? {
        let next = CodeTiming.shouldCopyNext(account, at: time)
        let value: String
        do {
            value = try OTP.code(for: account, at: next ? CodeTiming.windowEnd(account, at: time) : time)
        } catch {
            present(.failure(UserMessage.text(for: error, context: .save)), source: .action)
            return nil
        }
        guard copyToPasteboard(value, kind: .code, to: pasteboard) else {
            present(.failure(UserMessage.copyFailed), source: .action)
            return nil
        }
        announce(next ? "Copied the next code for \(account.displayName)" : "Copied \(account.displayName)")
        return value
    }
}
