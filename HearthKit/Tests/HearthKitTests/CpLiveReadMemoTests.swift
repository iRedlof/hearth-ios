import Testing
@testable import HearthKit

@Suite("The extension's Live Activity read memo")
struct CpLiveReadMemoTests {
    @Test("Nothing is the last before a read is remembered")
    func emptyMemoHasNoLast() {
        #expect(!CpLiveReadMemo<String>().isLast("in line"))
    }

    @Test("The remembered read is the last; another read is not")
    func remembersTheLastRead() {
        let memo = CpLiveReadMemo<String>()
        memo.remember("in line")
        #expect(memo.isLast("in line"))
        #expect(!memo.isLast("offer"))
    }

    @Test("A newer read replaces the last")
    func newerReadReplaces() {
        let memo = CpLiveReadMemo<String>()
        memo.remember("in line")
        memo.remember("offer")
        #expect(memo.isLast("offer"))
        #expect(!memo.isLast("in line"))
    }
}
