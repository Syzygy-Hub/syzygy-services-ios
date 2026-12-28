import Testing
import Combine
import Network
@testable import SyzygyServices
import SyzygyFoundation

@Suite("Connectivity")
struct NWPathConnectivityProviderTests {

    /// A provider whose path statuses are sent by the test.
    private struct Fake {
        let provider: NWPathConnectivityProvider
        let send: @Sendable (NWPath.Status) -> Void
        let stops: Locked<Int>
    }

    private func makeProvider() -> Fake {
        let handler = Locked<(@Sendable (NWPath.Status) -> Void)?>(nil)
        let stops = Locked(0)
        let provider = NWPathConnectivityProvider(monitor: { send in
            handler.mutate { $0 = send }
            return { stops.mutate { $0 += 1 } }
        })
        return Fake(provider: provider, send: { handler.value?($0) }, stops: stops)
    }

    @Test("Starts unknown; satisfied is connected, anything else disconnected")
    func states() {
        let fake = makeProvider()
        let (provider, send) = (fake.provider, fake.send)
        #expect(provider.state == .unknown && !provider.isConnected)
        send(.satisfied)
        #expect(provider.state == .connected && provider.isConnected)
        send(.unsatisfied)
        #expect(provider.state == .disconnected)
        send(.satisfied)
        send(.requiresConnection)
        #expect(provider.state == .disconnected)
    }

    @Test("Listeners get the current value, then only changes")
    func changesOnly() {
        let fake = makeProvider()
        let (provider, send) = (fake.provider, fake.send)
        let early = Locked<[ConnectivityState]>([])
        let late = Locked<[ConnectivityState]>([])
        let first = provider.statePublisher.sink { state in early.mutate { $0.append(state) } }
        send(.satisfied)
        send(.satisfied)
        let second = provider.statePublisher.sink { state in late.mutate { $0.append(state) } }
        send(.unsatisfied)
        send(.requiresConnection)
        #expect(early.value == [.unknown, .connected, .disconnected])
        #expect(late.value == [.connected, .disconnected])
        _ = (first, second)
    }

    @Test("Nothing is emitted after dispose, which may be called twice")
    func dispose() {
        let fake = makeProvider()
        let (provider, send, stops) = (fake.provider, fake.send, fake.stops)
        let seen = Locked<[ConnectivityState]>([])
        let finished = Locked(0)
        let subscription = provider.statePublisher.sink(
            receiveCompletion: { _ in finished.mutate { $0 += 1 } },
            receiveValue: { state in seen.mutate { $0.append(state) } }
        )
        provider.dispose()
        provider.dispose()
        send(.satisfied)
        #expect(seen.value == [.unknown])
        #expect(provider.state == .unknown)
        #expect(finished.value == 1 && stops.value == 1)
        _ = subscription
    }

    @Test("The real path monitor leaves unknown")
    func realMonitor() async {
        let provider = NWPathConnectivityProvider()
        defer { provider.dispose() }
        #expect(await eventually { provider.state != .unknown })
    }
}
