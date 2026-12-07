// CombineStub.swift
//
// TEST-ONLY stub. BrewStores.swift imports Combine for ObservableObject /
// @Published, and Combine does not exist on Linux. This minimal stub
// provides exactly the Combine API surface BrewStores.swift uses, so
// the host tests can compile and run on this VM. It is NOT part of
// the app and must never be added to Package.swift or any app target.
//
// Built by run-host-tests.sh as a separate module named Combine:
//   swiftc -emit-module -module-name Combine -o Combine.swiftmodule \
//       -c -o Combine.o CombineStub.swift
//
// v1.1.0: the stub grew a REAL publisher. Before v1.1.0,
// `ObservableObjectPublisher.send()` was a no-op and there was no
// `.sink`, so a host test could not observe a child store changing
// at all — the v1.1.0 parent-forwarding proof (BrewStoreState must
// re-emit when a child store changes) would have been vacuous:
// it would have passed or failed for the wrong reason. The stub
// now mirrors the real Combine behaviour the app relies on:
//   - one subscriber list per object instance, shared by every
//     `objectWillChange` access on that instance (a fresh
//     publisher value each time, same backing box — exactly how
//     the real `ObservableObjectPublisher` behaves);
//   - `send()` notifies every subscriber synchronously, in
//     registration order;
//   - `sink(receiveValue:)` returns an `AnyCancellable` that
//     unregisters on cancel / deinit, and `store(in:)` retains it
//     in a set — the same lifetime rule as real Combine;
//   - `@Published` emits `objectWillChange` on every set via the
//     enclosing-instance subscript, mirroring real Combine's
//     willChange-before-set (the stub sends after the assignment;
//     the test only asserts that an emission happened, never its
//     order relative to the value, so the difference is
//     unobservable here).
// The stub still carries no other Combine API: no Subjects, no
// operators, no schedulers. If BrewStores.swift starts using more,
// extend this file — never the app.

import Foundation

/// Minimal ObservableObject: the real protocol's publisher
/// requirements are never touched by BrewStores.swift, so the stub
/// carries none of them — except `objectWillChange`, which
/// `BrewStoreState.recordPurchase` (v1.0.6) calls to re-render
/// rows after a purchase is recorded, and which v1.1.0's
/// parent-forwards-child forwarding subscribes to.
public protocol ObservableObject: AnyObject {
    var objectWillChange: ObservableObjectPublisher { get }
}

/// One subscriber list, shared by every `objectWillChange` access
/// on one object instance. A class (not a struct): the publisher
/// value returned by each access is a fresh struct, but it must
/// share state with every other access on the same instance.
final class _ObjectWillChangeBox {
    private let lock = NSLock()
    private var subscribers: [UUID: () -> Void] = [:]

    func add(_ fn: @escaping () -> Void) -> UUID {
        lock.lock()
        defer { lock.unlock() }
        let id = UUID()
        subscribers[id] = fn
        return id
    }

    func remove(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        subscribers.removeValue(forKey: id)
    }

    func send() {
        lock.lock()
        let fns = Array(subscribers.values)
        lock.unlock()
        for fn in fns { fn() }
    }
}

/// Registry mapping each ObservableObject instance to its box.
/// Keyed by ObjectIdentifier; the registry holds the BOX only,
/// never the object, so it cannot keep a store alive.
private final class _PublisherRegistry {
    static let shared = _PublisherRegistry()
    private let lock = NSLock()
    private var boxes: [ObjectIdentifier: _ObjectWillChangeBox] = [:]

    func box(for object: AnyObject) -> _ObjectWillChangeBox {
        lock.lock()
        defer { lock.unlock() }
        let id = ObjectIdentifier(object)
        if let box = boxes[id] { return box }
        let box = _ObjectWillChangeBox()
        boxes[id] = box
        return box
    }
}

public struct ObservableObjectPublisher {
    let box: _ObjectWillChangeBox

    public func send() { box.send() }

    /// Mirrors real Combine's `sink(receiveValue:)` on
    /// ObservableObjectPublisher (Output == Void, Failure == Never).
    public func sink(receiveValue: @escaping () -> Void) -> AnyCancellable {
        let id = box.add(receiveValue)
        return AnyCancellable { [weak box] in box?.remove(id) }
    }
}

extension ObservableObject {
    public var objectWillChange: ObservableObjectPublisher {
        ObservableObjectPublisher(box: _PublisherRegistry.shared.box(for: self))
    }
}

/// Minimal AnyCancellable: cancel-on-deinit and `store(in:)`, the
/// two behaviours the app and the host tests rely on. A dropped
/// cancellable unregisters its subscription — exactly like real
/// Combine, so a test that forgets to retain a subscription fails
/// instead of silently passing. @unchecked Sendable, like the real
/// AnyCancellable: host tests hop it out of `MainActor.run`, which
/// requires its result to be Sendable.
public final class AnyCancellable: Hashable, @unchecked Sendable {
    private let cancelHandler: () -> Void
    private let lock = NSLock()
    private var isCancelled = false

    public init(_ cancel: @escaping () -> Void = {}) {
        self.cancelHandler = cancel
    }

    public func cancel() {
        lock.lock()
        defer { lock.unlock() }
        guard !isCancelled else { return }
        isCancelled = true
        cancelHandler()
    }

    deinit { cancel() }

    public func store(in set: inout Set<AnyCancellable>) {
        set.insert(self)
    }

    public static func == (lhs: AnyCancellable, rhs: AnyCancellable) -> Bool {
        lhs === rhs
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

/// Minimal @Published: only the wrapped value is ever read or
/// written by BrewStores.swift (no projectedValue / Publisher use).
///
/// v1.1.0: the enclosing-instance subscript makes a set emit the
/// enclosing ObservableObject's objectWillChange, mirroring real
/// Combine. Without it, a host-side `sources.append(...)` changed
/// the value but never notified anyone, and no forwarding test
/// could observe a child change. Every @Published in the
/// host-compiled sources lives on an ObservableObject class, so
/// the subscript applies everywhere it is used; value-type owners
/// (none in the host-compiled sources) keep the plain wrappedValue
/// path.
@propertyWrapper
public struct Published<Value> {
    public var wrappedValue: Value

    public init(wrappedValue: Value) {
        self.wrappedValue = wrappedValue
    }

    public static subscript<EnclosingSelf: ObservableObject>(
        _enclosingInstance instance: EnclosingSelf,
        wrapped wrappedKeyPath: ReferenceWritableKeyPath<EnclosingSelf, Value>,
        storage storageKeyPath: ReferenceWritableKeyPath<EnclosingSelf, Self>
    ) -> Value {
        get { instance[keyPath: storageKeyPath].wrappedValue }
        set {
            instance[keyPath: storageKeyPath].wrappedValue = newValue
            instance.objectWillChange.send()
        }
    }
}
