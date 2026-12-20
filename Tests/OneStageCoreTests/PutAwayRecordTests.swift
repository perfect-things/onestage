import Foundation
import Testing
@testable import OneStageCore

struct PutAwayRecordTests {
    @Test func keepsOnlyAppsStillRunningUnderTheSamePID() {
        let record = PutAwayRecord(apps: [10: "com.a", 11: "com.b", 12: "com.c"], windows: [])
        // 11 quit; 12 was reused by another app.
        let valid = record.stillValid(running: [10: "com.a", 12: "com.other"], windows: [])
        #expect(valid.apps == [10: "com.a"])
    }

    @Test func keepsOnlyWindowsThatStillExist() {
        let record = PutAwayRecord(apps: [:], windows: [1, 2, 3])
        #expect(record.stillValid(running: [:], windows: [2, 3, 4]).windows == [2, 3])
    }

    @Test func roundTripsAndClearsWhenEmpty() throws {
        let defaults = try #require(UserDefaults(suiteName: "PutAwayRecordTests"))
        defaults.removePersistentDomain(forName: "PutAwayRecordTests")
        let record = PutAwayRecord(apps: [10: "com.a"], windows: [7])
        record.save(defaults)
        #expect(PutAwayRecord.load(defaults) == record)
        PutAwayRecord().save(defaults)
        #expect(defaults.data(forKey: PutAwayRecord.key) == nil)
        #expect(PutAwayRecord.load(defaults).isEmpty)
    }
}

@MainActor
struct PutAwayLedgerTests {
    private func defaults(_ name: String) throws -> UserDefaults {
        let d = try #require(UserDefaults(suiteName: name))
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func showingAWindowForgetsItAndItsApp() throws {
        let ledger = PutAwayLedger(defaults: try defaults("ledger.shown"))
        ledger.hidApp(10, bundleID: "com.a")
        ledger.putAway(7)
        ledger.shown(7, pid: 10)
        #expect(ledger.record.isEmpty)
    }

    @Test func adoptsOnlyWhatIsStillValidAndKeepsItsOwn() throws {
        let d = try defaults("ledger.adopt")
        PutAwayRecord(apps: [10: "com.a", 11: "com.gone"], windows: [1, 2]).save(d)
        let ledger = PutAwayLedger(defaults: d)
        ledger.putAway(9)
        let valid = ledger.adoptPrevious(running: [10: "com.a"], windows: [2, 9])
        #expect(valid == PutAwayRecord(apps: [10: "com.a"], windows: [2]))
        #expect(ledger.record == PutAwayRecord(apps: [10: "com.a"], windows: [2, 9]))
    }

    @Test func takeAllHandsEverythingBackAndClearsTheSavedRecord() throws {
        let d = try defaults("ledger.take")
        let ledger = PutAwayLedger(defaults: d)
        ledger.hidApp(10, bundleID: "com.a")
        ledger.save()
        #expect(!PutAwayRecord.load(d).isEmpty)
        #expect(ledger.takeAll() == PutAwayRecord(apps: [10: "com.a"], windows: []))
        #expect(ledger.record.isEmpty && PutAwayRecord.load(d).isEmpty)
    }
}
