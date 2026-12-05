import Foundation
import Testing
@testable import PRime

struct TestHostTests {
    @Test func hostAppKnowsItIsUnderTest() {
        #expect(ProcessInfo.processInfo.isRunningTests)
    }

    @Test func startingTheStoreDoesNothingUnderTest() async {
        let store = AppStore()
        await store.start()
        // Looking for a saved token would have ended the starting state.
        #expect(store.isStarting)
        #expect(!store.isSignedIn)
    }
}
