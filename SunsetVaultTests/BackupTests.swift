import LocalAuthentication
import XCTest
@testable import SunsetVault

/// Every password here is made up.
@MainActor
final class BackupTests: XCTestCase {
    private let password = "fake backup phrase å 1"
    private func sample() -> BackupContents {
        var vault = VaultData(); DemoData.add(to: &vault)
        for i in vault.accounts.indices { vault.accounts[i].hasPassword = i < 2 }
        return BackupContents(created: Date(timeIntervalSince1970: 1_800_000_000), vault: vault,
                              passwords: [vault.accounts[0].id: "FINDME-1", vault.accounts[1].id: "FINDME-å🔑"], themes: [])
    }
    private func makeStore(_ storage: MemoryStorage = MemoryStorage()) -> AppStore {
        Gate.skipForDemo = true
        let suite = "test-\(UUID().uuidString)"
        return AppStore(folder: FileManager.default.temporaryDirectory.appending(path: suite), storage: storage, keys: .test, defaults: UserDefaults(suiteName: suite)!)
    }
    private func all(_ store: AppStore) throws -> [UUID: String] { try store.secure.passwords(for: store.data.accounts.map(\.id), LAContext()) }

    func testRoundTripAndNothingReadable() throws {
        let c = sample(), file = try Backup.seal(c, password: password)
        XCTAssertEqual(try Backup.open(file, password: password), c)
        XCTAssertNil(file.range(of: Data("FINDME".utf8)))
        XCTAssertNil(file.range(of: Data("Fjord".utf8)))
        XCTAssertNotEqual(file, try Backup.seal(c, password: password), "Every backup needs its own salt")
        // The same å typed as two code points still opens it.
        XCTAssertEqual(try Backup.open(file, password: password.decomposedStringWithCanonicalMapping), c)
    }

    func testWrongPasswordAndDamage() throws {
        let file = try Backup.seal(sample(), password: password, rounds: 100_000)
        func expect(_ data: Data, _ p: String, _ e: BackupError, line: UInt = #line) {
            XCTAssertThrowsError(try Backup.open(data, password: p), line: line) { XCTAssertEqual($0 as? BackupError, e, line: line) }
        }
        expect(file, password + "x", .wrongPassword)
        expect(file, "", .wrongPassword)
        for i in [10, 45, file.count / 2, file.count - 1] { var bad = file; bad[i] ^= 1; expect(bad, password, .wrongPassword) }
        expect(file.dropLast(5), password, .wrongPassword)
        expect(file.prefix(30), password, .notABackup)
        expect(Data("hello".utf8), password, .notABackup)
        var newer = file; newer[4] = 9; expect(newer, password, .newerFormat)
        var slow = file; slow[5] = 0xFF; expect(slow, password, .notABackup)
        var weak = file; weak[5] = 0; weak[6] = 0; weak[7] = 0; weak[8] = 1; expect(weak, password, .notABackup)
    }

    func testStrangeContentsAreRefused() throws {
        var twice = sample(); twice.vault.accounts.append(twice.vault.accounts[0])
        XCTAssertThrowsError(try Backup.open(Backup.seal(twice, password: password, rounds: 100_000), password: password)) { XCTAssertEqual($0 as? BackupError, .damaged) }
        var future = sample(); future.vault.format = 99
        XCTAssertThrowsError(try Backup.open(Backup.seal(future, password: password, rounds: 100_000), password: password)) { XCTAssertEqual($0 as? BackupError, .newerFormat) }
        var stray = sample(); stray.passwords[UUID()] = "x"
        XCTAssertEqual(try Backup.open(Backup.seal(stray, password: password, rounds: 100_000), password: password).passwords.count, 2)
    }

    func testBackUpHereRestoreOnAnotherMac() async throws {
        let old = makeStore(); await old.finishSetup(emails: [], demo: true)
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".sunsetvault")
        defer { try? FileManager.default.removeItem(at: url) }
        let saved = await old.makeBackup(password: password, to: url)
        XCTAssertTrue(saved); XCTAssertNotNil(old.prefs.lastBackup)

        let new = makeStore()
        XCTAssertEqual(new.phase, .welcome)
        let restored = await new.restore(try Backup.open(Data(contentsOf: url), password: password))
        XCTAssertTrue(restored)
        XCTAssertEqual(new.data, old.data)
        XCTAssertEqual(try all(new), try all(old))
        XCTAssertFalse(try all(new).isEmpty)
        new.lock(); await new.unlock()
        XCTAssertEqual(new.data, old.data)
        XCTAssertEqual(try all(new), try all(old))
    }

    func testRestoreOverDataAndUndo() async throws {
        let store = makeStore(); await store.finishSetup(emails: [], demo: true)
        let before = store.data, passwords = try all(store), c = sample()
        let ok = await store.restore(c)
        XCTAssertTrue(ok); XCTAssertEqual(store.data, c.vault); XCTAssertEqual(try all(store), c.passwords); XCTAssertTrue(store.canUndoRestore)
        store.lock(); await store.unlock()
        XCTAssertTrue(store.canUndoRestore)
        await store.undoRestore()
        XCTAssertEqual(store.data, before); XCTAssertEqual(try all(store), passwords); XCTAssertFalse(store.canUndoRestore)
    }

    func testFailedRestoreChangesNothing() async throws {
        let storage = MemoryStorage(), store = makeStore(storage); await store.finishSetup(emails: [], demo: true)
        let before = store.data, passwords = try all(store)
        storage.failNextSave = true
        let ok = await store.restore(sample())
        XCTAssertFalse(ok); XCTAssertNotNil(store.errorText)
        XCTAssertEqual(store.data, before); XCTAssertEqual(try all(store), passwords)
        store.lock(); await store.unlock()
        XCTAssertEqual(store.data, before); XCTAssertEqual(try all(store), passwords)
    }

    func testLockingDuringTheRestorePromptChangesNothing() async throws {
        let store = makeStore(); await store.finishSetup(emails: [], demo: true)
        let before = store.data, passwords = try all(store)
        Gate.whileAsking = { store.lock() }
        let ok = await store.restore(sample())
        Gate.whileAsking = nil
        XCTAssertFalse(ok); XCTAssertEqual(store.phase, .locked)
        await store.unlock()
        XCTAssertEqual(store.data, before); XCTAssertEqual(try all(store), passwords)
        store.lock()
        let locked = await store.restore(sample())
        XCTAssertFalse(locked, "A healthy locked vault can't be replaced")
    }

    func testFailedSecondRestoreKeepsTheFirstUndo() async throws {
        let storage = MemoryStorage(), store = makeStore(storage); await store.finishSetup(emails: [], demo: true)
        let before = store.data, passwords = try all(store)
        _ = await store.restore(sample())
        storage.failNextSave = true
        let ok = await store.restore(sample())
        XCTAssertFalse(ok)
        await store.undoRestore()
        XCTAssertEqual(store.data, before); XCTAssertEqual(try all(store), passwords)
    }

    func testFailedRescueKeepsTheOldFileAndKey() async throws {
        let storage = MemoryStorage(), store = makeStore(storage); await store.finishSetup(emails: [], demo: true)
        store.lock()
        let bad = Data("SVLT1garbage".utf8), ring = storage.data
        try bad.write(to: store.secure.file)
        await store.unlock()
        storage.failNextSave = true
        let ok = await store.restore(sample())
        XCTAssertFalse(ok); XCTAssertEqual(storage.data, ring); XCTAssertEqual(try Data(contentsOf: store.secure.file), bad)
        XCTAssertEqual(store.phase, .locked)
    }

    func testWeakBackupPasswordsAreRefused() {
        for weak in ["", "short1!", "password123", "aaaaaaaaaaaaaaaa", "1234567890"] { XCTAssertFalse(Backup.accepts(weak), weak) }
        XCTAssertTrue(Backup.accepts("violet harbor 27 lamps"))
    }

    func testDamagedVaultCanBeRescued() async throws {
        let store = makeStore(); await store.finishSetup(emails: [], demo: true)
        store.lock()
        try Data("SVLT1garbage".utf8).write(to: store.secure.file)
        await store.unlock()
        XCTAssertEqual(store.phase, .locked); XCTAssertTrue(store.needsRescue)
        let ok = await store.restore(sample())
        XCTAssertTrue(ok); XCTAssertEqual(store.phase, .unlocked); XCTAssertFalse(store.needsRescue)
        let kept = try FileManager.default.contentsOfDirectory(atPath: store.secure.folder.path).filter { $0.hasPrefix("vault-unreadable") }
        XCTAssertEqual(kept.count, 1)
        await store.eraseEverything()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.secure.folder.path).filter { $0.hasPrefix("vault") }.isEmpty)
    }

    /// A new Mac has a different chip, so the copied key can't work there. The lock screen must offer a restore.
    func testDataCopiedToAnotherMacCanBeRescued() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), storage = MemoryStorage()
        func mac(_ keys: DeviceKeys) -> AppStore {
            AppStore(folder: folder, storage: storage, keys: keys, defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!)
        }
        Gate.skipForDemo = true
        let old = mac(.test); await old.finishSetup(emails: [], demo: true); old.lock()
        let other = TestKey(key: .init())
        let new = mac(DeviceKeys(create: { other }, load: { _ in other }))
        await new.unlock()
        XCTAssertEqual(new.phase, .locked); XCTAssertTrue(new.needsRescue)
        let c = sample(), ok = await new.restore(c)
        XCTAssertTrue(ok); XCTAssertEqual(new.data, c.vault); XCTAssertEqual(try all(new), c.passwords)
    }

    func testCancellingUnlockDoesNotOfferARestore() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), storage = MemoryStorage()
        Gate.skipForDemo = true
        let first = AppStore(folder: folder, storage: storage, keys: .test, defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!)
        await first.finishSetup(emails: [], demo: true)
        let store = AppStore(folder: folder, storage: storage, keys: DeviceKeys(create: DeviceKeys.test.create, load: { _ in throw LAError(.userCancel) }),
                             defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!)
        await store.unlock()
        XCTAssertEqual(store.phase, .locked); XCTAssertFalse(store.needsRescue); XCTAssertNil(store.errorText)
    }

    /// Only the data file is damaged, so the newer passwords in the Keychain must win over the older ones in the backup.
    func testRescueKeepsPasswordsChangedAfterTheBackup() async throws {
        let store = makeStore(); await store.finishSetup(emails: [], demo: true)
        let bank = store.data.accounts[0], other = store.data.accounts[1]
        let backup = BackupContents(vault: store.data, passwords: try all(store), themes: [])
        store.setPassword("fake-changed-later", for: bank)
        store.lock()
        try Data("SVLT1garbage".utf8).write(to: store.secure.file)
        await store.unlock()
        let ok = await store.restore(backup)
        XCTAssertTrue(ok)
        let now = try all(store)
        XCTAssertEqual(now[bank.id], "fake-changed-later"); XCTAssertEqual(now[other.id], backup.passwords[other.id]); XCTAssertEqual(now.count, backup.passwords.count)
        XCTAssertEqual(store.account(bank.id)?.passwordStrength, PasswordStrength("fake-changed-later").level)
        XCTAssertEqual(store.account(bank.id)?.passwordChanged, backup.created)
    }

    func testFailedUndoOfARestoreLosesNothing() async throws {
        let storage = MemoryStorage(), store = makeStore(storage); await store.finishSetup(emails: [], demo: true)
        let before = store.data, passwords = try all(store), c = sample()
        _ = await store.restore(c)
        let folder = store.secure.folder.path
        // First the file can't be saved, then the Keychain refuses.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        await store.undoRestore()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        XCTAssertNotNil(store.errorText)
        storage.failNextSave = true
        await store.undoRestore()
        store.lock(); await store.unlock()
        XCTAssertEqual(store.data, c.vault); XCTAssertEqual(try all(store), c.passwords); XCTAssertTrue(store.canUndoRestore)
        await store.undoRestore()
        XCTAssertEqual(store.data, before); XCTAssertEqual(try all(store), passwords)
    }

    func testBackupWorksWithYourOwnTheme() async throws {
        let store = makeStore(); await store.finishSetup(emails: [], demo: true)
        // A color picker gives numbers that a hex color can't hold exactly.
        var theme = ThemeSpec.miami; theme.id = UUID(); theme.accent = RGB(r: 0.1234, g: 0.5678, b: 0.9012)
        try store.themes.save(theme)
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".sunsetvault")
        defer { try? FileManager.default.removeItem(at: url) }
        let ok = await store.makeBackup(password: password, to: url)
        XCTAssertTrue(ok, store.errorText ?? "")
        XCTAssertEqual(try Backup.open(Data(contentsOf: url), password: password).themes.map(\.id), [theme.id])
    }

    func testFailedBackupKeepsTheOneItWouldReplace() async throws {
        let store = makeStore(); await store.finishSetup(emails: [], demo: true)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), url = folder.appending(path: "mine.sunsetvault")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path); try? FileManager.default.removeItem(at: folder) }
        let good = Data("an older good backup".utf8)
        try good.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let ok = await store.makeBackup(password: password, to: url)
        XCTAssertFalse(ok); XCTAssertEqual(try Data(contentsOf: url), good); XCTAssertNil(store.prefs.lastBackup)
    }
}
