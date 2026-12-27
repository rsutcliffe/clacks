import FastLink
import Testing
@testable import Farside

@MainActor struct DoctorTests {
    @Test func itNamesWhatIsInTheWayAndSaysNothingWhenNothingIs() {
        var mac = Computer()
        mac.wakesForNetwork = true
        #expect(DoctorSheet.findings(route: .fast, helperAnswers: nil, inputBlocked: false, roundTrip: 12, computer: mac, bundled: nil).isEmpty)
        #expect(DoctorSheet.findings(route: .secure, helperAnswers: false, inputBlocked: false, roundTrip: 12, computer: mac, bundled: nil).count == 1)
        mac.wakesForNetwork = false
        #expect(DoctorSheet.findings(route: .open, helperAnswers: true, inputBlocked: true, roundTrip: 400, computer: mac, bundled: nil).count == 5)
    }
}
