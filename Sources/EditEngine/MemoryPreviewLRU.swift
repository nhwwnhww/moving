import Foundation

/// Thread-safe, fixed-capacity Least-Recently-Used cache.
/// Mutations return evicted `(key, value)` pairs so callers can release expensive underlying resources.
public final class LRUCache<Key: Hashable, Value>: @unchecked Sendable {
    private final class Node {
        let key: Key
        var value: Value
        var prev: Node?
        var next: Node?

        init(key: Key, value: Value) {
            self.key = key
            self.value = value
        }
    }

    public let capacity: Int
    private let lock = NSLock()
    private var map: [Key: Node] = [:]
    private var head: Node? // Most recently used
    private var tail: Node? // Least recently used

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return map.count
    }

    public func get(_ key: Key) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard let node = map[key] else { return nil }
        moveToFront(node)
        return node.value
    }

    public func contains(_ key: Key) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return map[key] != nil
    }

    @discardableResult
    public func set(_ key: Key, value: Value) -> [(Key, Value)] {
        lock.lock()
        defer { lock.unlock() }

        if let existing = map[key] {
            existing.value = value
            moveToFront(existing)
            return []
        }

        let node = Node(key: key, value: value)
        map[key] = node
        insertAtFront(node)

        var evicted: [(Key, Value)] = []
        while map.count > capacity, let oldest = tail {
            removeNode(oldest)
            map.removeValue(forKey: oldest.key)
            evicted.append((oldest.key, oldest.value))
        }
        return evicted
    }

    @discardableResult
    public func remove(_ key: Key) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard let node = map.removeValue(forKey: key) else { return nil }
        removeNode(node)
        return node.value
    }

    @discardableResult
    public func removeAll(where predicate: (Key) -> Bool) -> [(Key, Value)] {
        lock.lock()
        defer { lock.unlock() }
        let matchingKeys = map.keys.filter(predicate)
        var removed: [(Key, Value)] = []
        removed.reserveCapacity(matchingKeys.count)
        for key in matchingKeys {
            if let node = map.removeValue(forKey: key) {
                removeNode(node)
                removed.append((key, node.value))
            }
        }
        return removed
    }

    @discardableResult
    public func removeAll() -> [(Key, Value)] {
        lock.lock()
        defer { lock.unlock() }
        var removed: [(Key, Value)] = []
        removed.reserveCapacity(map.count)
        var cur = head
        while let node = cur {
            removed.append((node.key, node.value))
            cur = node.next
        }
        map.removeAll()
        head = nil
        tail = nil
        return removed
    }

    // MARK: - Doubly Linked List Helpers (lock held)

    private func insertAtFront(_ node: Node) {
        node.prev = nil
        node.next = head
        head?.prev = node
        head = node
        if tail == nil {
            tail = node
        }
    }

    private func moveToFront(_ node: Node) {
        guard head !== node else { return }
        removeNode(node)
        insertAtFront(node)
    }

    private func removeNode(_ node: Node) {
        let prev = node.prev
        let next = node.next
        if let prev {
            prev.next = next
        } else {
            head = next
        }
        if let next {
            next.prev = prev
        } else {
            tail = prev
        }
        node.prev = nil
        node.next = nil
    }
}
