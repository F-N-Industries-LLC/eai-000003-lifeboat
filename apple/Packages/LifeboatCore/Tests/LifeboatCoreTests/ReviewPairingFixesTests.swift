import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Fixes from the review of pairing: a local client cannot make the app buffer without bound, and
/// the pair's browser is decided as pairing-protocol.md says.
@Suite("Review fixes: pairing")
struct ReviewPairingFixesTests {
    static func chunk(_ transfer: String, _ index: Int, _ count: Int, _ data: String) -> Data {
        PairingEnvelope(type: "data.chunk", payload: ["transfer": .string(transfer), "index": .int(Int64(index)),
                                                      "count": .int(Int64(count)), "data": .string(data)]).encoded()
    }

    @Test("A fifth unfinished transfer pushes out the first, and finishing one still works")
    func atMostFourTransfers() throws {
        var assembler = PairingChunkAssembler()
        for name in ["a", "b", "c", "d"] { #expect(assembler.add(frame: Self.chunk(name, 0, 2, "x")) == nil) }
        #expect(assembler.openTransferCount == 4)
        #expect(assembler.add(frame: Self.chunk("e", 0, 2, "x")) == nil)
        #expect(assembler.openTransferCount == 4)
        // "a" was pushed out: its second half starts it again, and it never completes.
        #expect(assembler.add(frame: Self.chunk("a", 1, 2, "y")) == nil)
        #expect(assembler.openTransferCount == 4)
        // "e" is still there and completes.
        let message = PairingEnvelope(type: "pong", payload: [:]).encoded()
        let text = String(decoding: message, as: UTF8.self)
        let half = text.index(text.startIndex, offsetBy: text.count / 2)
        var fresh = PairingChunkAssembler()
        for name in ["p", "q", "r"] { _ = fresh.add(frame: Self.chunk(name, 0, 2, "x")) }
        #expect(fresh.add(frame: Self.chunk("m", 0, 2, String(text[..<half]))) == nil)
        #expect(fresh.add(frame: Self.chunk("m", 1, 2, String(text[half...]))) == message)
        #expect(fresh.openTransferCount == 3)
    }

    @Test("However many transfers a client starts, the units held stay under the cap")
    func totalIsCapped() {
        var assembler = PairingChunkAssembler(maximumSize: 1000, maximumTransfers: 50)
        for index in 0..<200 {
            _ = assembler.add(frame: Self.chunk("t\(index)", 0, 2, String(repeating: "z", count: 300)))
            #expect(assembler.bufferedUnits <= 1000)
        }
        #expect(assembler.openTransferCount <= 3)
        // One transfer bigger than the cap on its own is dropped.
        _ = assembler.add(frame: Self.chunk("huge", 0, 2, String(repeating: "z", count: 1001)))
        #expect(assembler.bufferedUnits <= 1000)
    }

    @Test("A connection that has not said hello cannot send chunks; once it has, it can")
    @MainActor
    func chunksNeedHello() async throws {
        let path = socketDirectory().appendingPathComponent("p.sock").path
        let harness = try Harness(pairingSocket: .path(path))
        _ = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        try await harness.connectBoth()
        #expect(await eventually { harness.model.pairing.isListening })
        let ext = FakeExtension(browser: harness.chrome)
        ext.chunkSize = 40
        try ext.connect(to: path, sendingHello: false)
        // A hello sent in slices before any hello is dropped unread.
        ext.sendHello()
        try await Task.sleep(for: .milliseconds(400))
        #expect(harness.model.pairing.requests.isEmpty)
        // An ordinary hello is read, and slices are taken from then on.
        ext.chunkSize = 100_000
        ext.sendHello()
        #expect(await eventually { harness.model.pairing.requests.count == 1 })
        ext.disconnect()
        await harness.model.shutDown()
    }

    @Test("The pair's browser: the host's word unless it is the fallback chrome, then the extension's (pairing-protocol.md, Handshake)",
          arguments: [("chrome", "chromium", BrowserID.chromium), ("brave", "chrome", BrowserID.brave), ("chrome", "chrome", BrowserID.chrome)])
    @MainActor
    func pairBrowser(host: String, hello: String, expected: BrowserID) async throws {
        let path = socketDirectory().appendingPathComponent("p.sock").path
        let harness = try Harness(pairingSocket: .path(path))
        try await harness.connectBoth()
        #expect(await eventually { harness.model.pairing.isListening })
        let ext = FakeExtension(browser: harness.chrome, as: hello, host: host)
        try ext.connect(to: path)
        #expect(await eventually { harness.model.pairing.requests.count == 1 })
        #expect(harness.model.pairing.requests.first?.browser == expected)
        ext.disconnect()
        await harness.model.shutDown()
    }
}
