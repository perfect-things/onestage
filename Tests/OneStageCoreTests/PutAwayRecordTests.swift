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
