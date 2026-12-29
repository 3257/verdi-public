import Foundation
import Testing
@testable import Verdi

/// A notification click or `open -b` can start a second Verdi from another build with the same
/// bundle identifier. The second one must hand over to the running copy, never to itself.
@Suite("One Verdi per session")
struct SingleInstanceTests {
    @Test("A live copy other than this process is the one to hand over to")
    func handsOverToTheOtherLiveCopy() {
        let copies = [SingleInstance.RunningCopy(processIdentifier: 10, isTerminated: false),
                      SingleInstance.RunningCopy(processIdentifier: 20, isTerminated: false)]
        #expect(SingleInstance.otherCopy(among: copies, currentProcess: 20)?.processIdentifier == 10)
    }

    @Test("Alone, or beside a copy that already ended, this process keeps running")
    func keepsRunningWhenAlone() {
        #expect(SingleInstance.otherCopy(among: [.init(processIdentifier: 20, isTerminated: false)],
                                         currentProcess: 20) == nil)
        #expect(SingleInstance.otherCopy(among: [.init(processIdentifier: 10, isTerminated: true),
                                                 .init(processIdentifier: 20, isTerminated: false)],
                                         currentProcess: 20) == nil)
        #expect(SingleInstance.otherCopy(among: [], currentProcess: 20) == nil)
    }
}
