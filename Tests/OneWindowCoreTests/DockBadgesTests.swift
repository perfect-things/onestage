import Foundation
import Testing
@testable import OneWindowCore

@Suite struct DockBadgesTests {
    @Test func applicationItemsWithALabel() {
        let ids = ["/A/Things.app": "things", "/A/Mail.app": "mail", "/A/Slack.app": "slack"]
        func item(_ path: String?, _ label: String?, subrole: String = "AXApplicationDockItem") -> DockBadges.Item {
            .init(subrole: subrole, url: path.map { URL(fileURLWithPath: $0) }, label: label)
        }
        let found = DockBadges.badges(from: [
            item("/A/Things.app", "4"),
            item("/A/Mail.app", nil),                                    // no badge
            item("/A/Slack.app", ""),                                    // a dot
            item("/Users/me/Downloads", "2", subrole: "AXFolderDockItem"),
            item(nil, "9"),
            item("/A/Unknown.app", "1"),
        ]) { ids[$0.path] }
        #expect(found == ["things": "4", "slack": ""])
    }
}
