import AppKit
import SwiftUI
import XCTest
@testable import Tessera

@MainActor
final class VaultLocationViewsTests: XCTestCase {
    private func makeInfo(in dir: URL) -> DamagedVaultInfo {
        let vault = dir.appendingPathComponent("vault.json")
        return DamagedVaultInfo(vault: vault, backup: VaultSidecar.backupURL(for: vault),
                                rollback: dir.appendingPathComponent("vault.json.rollback"))
    }

    func testDamagedVaultOptionsFollowTheAvailableCopies() throws {
        let dir = try makeScratchDirectory()
        let info = makeInfo(in: dir)

        XCTAssertEqual(DamagedVaultView.options(for: info).map(\.title),
                       ["Restore Previous Version", "Restore Copy from Before the Key Change"])
        XCTAssertEqual(DamagedVaultView.options(for: info).map(\.copy), [.backup, .rollback])
        XCTAssertEqual(DamagedVaultView.options(for: DamagedVaultInfo(vault: info.vault, backup: nil, rollback: info.rollback))
                        .map(\.copy), [.rollback])
        XCTAssertEqual(info.url(of: .backup), info.backup)
        XCTAssertEqual(info.url(of: .rollback), info.rollback)
        XCTAssertEqual(DamagedVaultView.options(for: DamagedVaultInfo(vault: info.vault, backup: nil, rollback: nil)), [])
    }

    func testADamagedVaultLeadsWithAKeptCopyAndAVaultWithoutAKeyHereWithAnotherFile() throws {
        let info = makeInfo(in: try makeScratchDirectory())
        let restores = DamagedVaultView.options(for: info).map(DamagedVaultView.Action.restore)
        let bare = DamagedVaultInfo(vault: info.vault, backup: nil, rollback: nil)

        XCTAssertEqual(DamagedVaultView.actions(for: .damaged, info: info), restores + [.openAnother])
        XCTAssertEqual(DamagedVaultView.actions(for: .keyNotHere, info: info), [.openAnother] + restores)
        XCTAssertEqual(DamagedVaultView.actions(for: .damaged, info: bare), [.openAnother])
        XCTAssertEqual(DamagedVaultView.actions(for: .keyNotHere, info: bare), [.openAnother])
        XCTAssertEqual(DamagedVaultView.Action.openAnother.title, "Open Another Vault File…")
    }

    func testAVaultFromANewerTesseraLeadsWithTheAppStoreThenItsKeptCopiesThenAnotherFile() throws {
        let info = makeInfo(in: try makeScratchDirectory())
        let restores = DamagedVaultView.options(for: info).map(DamagedVaultView.Action.restore)

        XCTAssertEqual(DamagedVaultView.actions(for: .newerFormat, info: info),
                       [.openAppStore] + restores + [.openAnother])
        XCTAssertEqual(DamagedVaultView.actions(for: .newerFormat, info: DamagedVaultInfo(vault: info.vault, backup: nil,
                                                                                           rollback: nil)),
                       [.openAppStore, .openAnother])
        XCTAssertEqual(DamagedVaultView.Action.openAppStore.title, "Open App Store")
        XCTAssertFalse(DamagedVaultView.detail(for: .damaged, path: "vault.json").contains("newer"))
        XCTAssertTrue(DamagedVaultView.title(for: .newerFormat).contains("Update Tessera"))
    }

    func testTheNewerVaultScreenOffersTheCopiesTesseraKept() throws {
        let rig = try makeModelRig()
        let model = rig.makeModel()
        let file = rig.vaultURL
        model.newerFormatVault = file
        XCTAssertEqual(CannotOpenView.info(for: .newerFormat, model: model),
                       DamagedVaultInfo(vault: file, backup: nil, rollback: nil))

        model.damagedVault = makeInfo(in: file.deletingLastPathComponent())

        XCTAssertEqual(CannotOpenView.info(for: .newerFormat, model: model), model.damagedVault)
    }

    func testOpenAppStoreOpensTesseraOnTheMacAppStore() throws {
        let info = makeInfo(in: try makeScratchDirectory())
        let opened = OpenedURLs()
        var view = DamagedVaultView(cause: .newerFormat, info: info, displayPath: { $0.lastPathComponent },
                                    restore: { _ in nil }, openAnother: { nil })
        view.appStore = AppStoreOpener(open: { opened.urls.append($0) })

        view.run(.openAppStore)

        XCTAssertEqual(opened.urls, [URL(string: "macappstore://apps.apple.com/app/id6788814172")])
    }

    func testTheBuiltInVaultIsNamedAndAnotherFileShowsItsPath() throws {
        let rig = try makeModelRig()
        let model = rig.makeModel()
        XCTAssertEqual(model.vaultDisplayName(rig.vaultURL), "Tessera’s vault")
        XCTAssertEqual(VaultLocationLabel.make(for: model), .builtIn(rig.vaultURL))

        let external = rig.directory.appendingPathComponent("shared.json")
        try rig.writeBytes(Data("{}".utf8), to: external)
        XCTAssertTrue(model.store.setExternal(external))
        let shared = model.store.vaultURL
        XCTAssertEqual(shared.lastPathComponent, "shared.json")
        XCTAssertEqual(model.vaultDisplayName(shared), model.homeRelative(shared))
        XCTAssertNotEqual(model.vaultDisplayName(shared), "Tessera’s vault")
        XCTAssertEqual(VaultLocationLabel.make(for: model), .path(model.homeRelative(shared)))
        XCTAssertTrue(model.resetConfirmation().message.contains(model.homeRelative(shared)))
    }

    func testTheBuiltInVaultIsNamedInTheResetConfirmation() throws {
        let rig = try makeModelRig()
        let model = rig.makeModel()
        XCTAssertTrue(model.resetConfirmation().message.hasPrefix("Moves Tessera’s vault to the Trash"),
                      model.resetConfirmation().message)
    }

    func testTheCannotOpenTextsNameTheVaultAndFollowTheCopyRules() {
        let path = "~/.local/share/tessera/vault.json"
        for cause in [DamagedVaultView.Cause.damaged, .keyNotHere, .newerFormat] {
            let detail = DamagedVaultView.detail(for: cause, path: path)
            XCTAssertTrue(detail.contains(path), detail)
            for text in [DamagedVaultView.title(for: cause), detail] {
                for banned in ["...", "—", "!", "'"] { XCTAssertFalse(text.contains(banned), text) }
            }
        }
        XCTAssertNotEqual(DamagedVaultView.title(for: .damaged), DamagedVaultView.title(for: .keyNotHere))
        XCTAssertFalse(DamagedVaultView.detail(for: .keyNotHere, path: path).contains("recovery passphrase"))
    }

    func testTheAccessLineNamesWhatSavesUse() throws {
        let vault = try makeScratchDirectory().appendingPathComponent("vault.json")

        XCTAssertEqual(VaultLocationSection.accessLine(for: VaultLocation(fileURL: vault, access: .container)),
                       "Built-in vault.")
        XCTAssertEqual(VaultLocationSection.accessLine(for: VaultLocation(fileURL: vault, access: .folder)),
                       "Shared with the tess CLI. Saves use its lock file and keep vault.json.bak.")
        XCTAssertEqual(VaultLocationSection.accessLine(for: VaultLocation(fileURL: vault, access: .fileOnly)),
                       "Shared with the tess CLI. Without folder access, saves skip the CLI’s lock file and backup.")
    }

    func testOnlyFileOnlyAccessOffersTheFolderGrant() throws {
        let dir = try makeScratchDirectory()
        let real = dir.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
        let target = real.appendingPathComponent("vault.json")
        try VaultFiles.write(Data("{}".utf8), to: target, mode: 0o600)
        let link = dir.appendingPathComponent("vault.json")
        try VaultFiles.symlink(link, to: target)

        XCTAssertEqual(VaultLocationSection.grantFolder(for: VaultLocation(fileURL: link, access: .fileOnly))?.path,
                       real.path)
        XCTAssertNil(VaultLocationSection.grantFolder(for: VaultLocation(fileURL: link, access: .folder)))
        XCTAssertNil(VaultLocationSection.grantFolder(for: VaultLocation(fileURL: link, access: .container)))
    }

    func testTheViewsRenderInBothAppearances() throws {
        let dir = try makeScratchDirectory()
        let info = makeInfo(in: dir)
        let path: (URL) -> String = { "~/.local/share/tessera/" + $0.lastPathComponent }
        var corners: [Bool: NSColor] = [:]
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            let damaged = try render(DamagedVaultView(info: info, displayPath: path, restore: { _ in nil },
                                                      openAnother: { nil })
                                        .background(Palette.background),
                                     size: CGSize(width: 520, height: 440), dark: dark, name: "damaged-\(suffix)")
            corners[dark] = damaged.colorAt(x: damaged.pixelsWide / 2, y: 4)
            _ = try render(DamagedVaultView(cause: .keyNotHere, info: info, displayPath: path, restore: { _ in nil },
                                            openAnother: { nil }, reset: {})
                            .background(Palette.background),
                           size: CGSize(width: 520, height: 480), dark: dark, name: "keynothere-\(suffix)")
            for access in [VaultLocation.Access.fileOnly, .folder] {
                let location = VaultLocation(fileURL: info.vault, access: access)
                _ = try render(Form {
                    VaultLocationSection(location: location, displayPath: path, grantFolderAccess: { nil })
                }
                .formStyle(.grouped),
                size: CGSize(width: 520, height: 200), dark: dark, name: "location-\(access)-\(suffix)")
            }
        }
        let light = try XCTUnwrap(corners[false]?.usingColorSpace(.sRGB))
        let dark = try XCTUnwrap(corners[true]?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(light.brightnessComponent, 0.9)
        XCTAssertLessThan(dark.brightnessComponent, 0.2)
    }

    private func render<V: View>(_ view: V, size: CGSize, dark: Bool, name: String) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        defer { window.close() }
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return rep
    }
}

@MainActor
private final class OpenedURLs {
    var urls: [URL] = []
}
