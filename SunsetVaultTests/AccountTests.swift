import XCTest
@testable import SunsetVault

@MainActor
final class AccountTests: XCTestCase {
    private func makeStore() async -> AppStore {
        Gate.skipForDemo = true
        let suite = "test-\(UUID().uuidString)"
        let store = AppStore(folder: FileManager.default.temporaryDirectory.appending(path: suite), storage: MemoryStorage(), keys: .test, defaults: UserDefaults(suiteName: suite)!)
        await store.finishSetup(emails: [], demo: true)
        XCTAssertEqual(store.phase, .unlocked)
        return store
    }

    func testSearchFilterSortAndGroup() async {
        let data = await makeStore().data
        XCTAssertEqual(AccountQuery(text: "bank").run(data).map(\.service), ["Fjord Bank"])
        XCTAssertEqual(AccountQuery(text: "old.inbox games").run(data).map(\.service), ["Arcade Plus"])
        XCTAssertEqual(AccountQuery(owner: .dad).run(data).map(\.service), ["Nordic Stream"])
        XCTAssertTrue(AccountQuery(withoutTwoFactor: true).run(data).allSatisfy { $0.twoFactor == .off })
        XCTAssertEqual(AccountQuery(sort: .importance).run(data).first?.category, .money)
        XCTAssertTrue(AccountQuery(archived: true).run(data).isEmpty)
        let groups = AccountQuery(groupByEmail: true).groups(data)
        XCTAssertEqual(groups.map(\.title), data.emails.map(\.address))
        XCTAssertEqual(groups.reduce(0) { $0 + $1.accounts.count }, data.accounts.count)
    }

    func testMovingKeepsAccountInChecklist() async {
        let store = await makeStore()
        var bank = store.data.accounts.first { $0.service == "Krona Savings" }!
        let safe = store.data.emails.first { $0.label == .main }!
        let old = bank.emailID
        bank.emailID = safe.id
        store.save(bank)
        XCTAssertEqual(store.account(bank.id)?.movingFrom, old)
        XCTAssertTrue(store.insights.moving.contains { $0.id == bank.id })
        bank = store.account(bank.id)!
        bank.emailID = old
        store.save(bank)
        XCTAssertNil(store.account(bank.id)?.movingFrom)
    }

    func testDeleteAndUndoBringsBackPasswordToo() async throws {
        let store = await makeStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undo = undo
        let before = store.data, account = store.data.accounts[0]
        try store.secure.setPasswords([account.id: "fake"])
        undo.beginUndoGrouping(); store.delete(account); undo.endUndoGrouping()
        XCTAssertNil(store.account(account.id))
        undo.undo()
        XCTAssertEqual(store.data, before)
        XCTAssertEqual(try store.secure.passwords(for: [account.id], .init()), [account.id: "fake"])
        undo.redo()
        XCTAssertNil(store.account(account.id))
        store.lock()
        await store.unlock()
        XCTAssertEqual(try store.secure.passwords(for: [account.id], .init()), [:])
    }

    func testLocksWhenIdleAndForgetsData() async {
        let store = await makeStore()
        store.lockIfIdle(now: .now.addingTimeInterval(299))
        XCTAssertEqual(store.phase, .unlocked)
        store.lockIfIdle(now: .now.addingTimeInterval(301))
        XCTAssertEqual(store.phase, .locked)
        XCTAssertEqual(store.data, VaultData())
        XCTAssertFalse(store.secure.isUnlocked)
        await store.unlock()
        XCTAssertFalse(store.data.accounts.isEmpty)
    }

    func testEraseReturnsToWelcome() async {
        let store = await makeStore()
        await store.eraseEverything()
        XCTAssertEqual(store.phase, .welcome)
        XCTAssertFalse(store.secure.exists)
    }

    /// An older copy of the data file, such as one from Time Machine, does not know the newest accounts.
    func testOlderDataFileDoesNotDeleteNewerPasswords() async throws {
        let store = await makeStore()
        let older = try Data(contentsOf: store.secure.file)
        let account = Account(service: "New Bank")
        store.save(account); store.setPassword("fake", for: account)
        store.lock()
        let newer = try Data(contentsOf: store.secure.file)
        try older.write(to: store.secure.file)
        await store.unlock(); store.lock()
        try newer.write(to: store.secure.file)
        await store.unlock()
        XCTAssertEqual(try store.secure.passwords(for: [account.id], .init()), [account.id: "fake"])
    }

    func testOwnFamilyMembers() async throws {
        let store = await makeStore()
        XCTAssertEqual(store.data.family.map(\.id), [.dad, .brother])
        var anna = Person(name: "Anna")
        store.change("add") { $0.save(anna) }
        var account = store.data.accounts[0]; account.owner = anna.id; account.handoverSteps = [.agree]
        store.save(account)
        anna.name = "Anna B"; store.change("rename") { $0.save(anna) }
        XCTAssertEqual(store.data.family.count, 3); XCTAssertEqual(store.data.name(of: anna.id), "Anna B")
        XCTAssertEqual(AccountQuery(owner: anna.id).run(store.data).map(\.id), [account.id])
        store.lock(); await store.unlock()
        XCTAssertEqual(store.data.name(of: store.account(account.id)!.owner), "Anna B")
        let count = store.data.accounts.count
        store.change("remove") { $0.remove(anna) }
        XCTAssertEqual(store.data.accounts.count, count); XCTAssertEqual(store.account(account.id)?.owner, .me); XCTAssertEqual(store.account(account.id)?.handoverSteps, [])
    }

    /// Exactly what version 1.1 writes: format 1, no "people", owners as plain words.
    func testDataFromBeforeOwnFamilyMembersStillOpens() throws {
        let json = #"""
        {"format":1,"hasDemoData":false,"emails":[],"subscriptions":[],"accounts":[{"id":"00000000-0000-0000-0000-0000000000AA","service":"Bank","website":"","username":"me",
        "twoFactor":"off","signIn":"password","category":"money","isFavorite":false,"isArchived":false,"notes":"","lastChanged":0,"owner":"dad","isDemo":false,
        "moveSteps":[],"handoverSteps":["agree"],"hasPassword":false,"passwordReused":false}]}
        """#
        var data = try SecureStore.decode(Data(json.utf8))
        XCTAssertEqual(data.accounts[0].owner, .dad); XCTAssertEqual(data.name(of: .dad), "Dad"); XCTAssertEqual(data.format, 1)
        // An app from before can't read other owners, so the format goes up and it says "newer version" instead of "damaged".
        data.save(Person(name: "Anna"))
        XCTAssertEqual(data.format, 2)
        XCTAssertEqual(try SecureStore.decode(JSONEncoder().encode(data)), data)
    }
}
