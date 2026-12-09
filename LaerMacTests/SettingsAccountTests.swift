import LaerCore
import Testing
@testable import Laer

struct SettingsAccountTests {
    @Test func activeAccountOffersSignOut() {
        let person = Person(personId: 7, fullName: "Sage Example")
        #expect(SettingsAccountAction(state: .ready(person), hasInstitution: true) == .signOut)
    }

    @Test func signedOutAccountRequiresAnInstitutionToSignIn() {
        #expect(SettingsAccountAction(state: .signingIn, hasInstitution: true) == .signIn)
        #expect(SettingsAccountAction(state: .signingIn, hasInstitution: false) == .chooseInstitution)
        #expect(SettingsAccountAction(state: .choosingSite, hasInstitution: false) == .chooseInstitution)
    }

    @Test func loadingAccountOffersNoSessionAction() {
        #expect(SettingsAccountAction(state: .launching, hasInstitution: true) == .none)
    }
}
