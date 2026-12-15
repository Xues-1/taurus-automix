import Foundation
import SwiftShims

// Mirror.Children produces a *value* even when a caller only wants its label. Look up the
// name and ownership in the same runtime metadata Mirror uses, then ask for just that child.
@_silgen_name("swift_reflectionMirror_recursiveCount")
private func fieldCount(_ type: Any.Type) -> Int
@_silgen_name("swift_reflectionMirror_displayStyle")
private func storageStyle<T>(_ value: T) -> CChar
@_silgen_name("swift_reflectionMirror_recursiveChildMetadata")
private func fieldType(_ type: Any.Type, _ index: Int, _ field: UnsafeMutablePointer<_FieldReflectionMetadata>) -> Any.Type
private typealias FreeLabel = @convention(c) (UnsafePointer<CChar>?) -> Void
@_silgen_name("swift_reflectionMirror_subscript")
private func fieldValue<T>(_ value: T, _ type: Any.Type, _ index: Int,
                           _ label: UnsafeMutablePointer<UnsafePointer<CChar>?>,
                           _ free: UnsafeMutablePointer<FreeLabel?>) -> Any

@objc(SGStoredField)
final class SGStoredField: NSObject {
    private typealias Location = (Any.Type, Int, Any.Type)
    private struct Key: Hashable { let type: ObjectIdentifier; let name: String }
    private static let lock = NSLock()
    // Store declarations (including absent ones), never an instance or a field value.
    private static var locations = [Key: Location?]()

    private static func locate(_ value: Any, _ name: String) -> Location? {
        let key = Key(type: ObjectIdentifier(type(of: value)), name: name)
        lock.lock()
        if let known = locations[key] { lock.unlock(); return known }
        lock.unlock()
        let found = find(value, name)
        lock.lock()
        locations[key] = .some(found)
        lock.unlock()
        return found
    }

    private static func find(_ value: Any, _ name: String) -> Location? {
        // An enum's child count depends on its *value*. Never query its fields by metatype,
        // even if CustomReflectable presents it as a struct.
        let style = UInt8(bitPattern: storageStyle(value))
        guard style == UInt8(ascii: "c") || style == UInt8(ascii: "s") || style == UInt8(ascii: "t") else { return nil }
        var owner: Any.Type? = type(of: value)
        while let current = owner {
            let parent: AnyClass? = (current as? AnyClass).flatMap { class_getSuperclass($0) }
            let start = parent.map(fieldCount) ?? 0
            let end = fieldCount(current)
            guard start <= end else { return nil }
            for i in start..<end {
                var field = _FieldReflectionMetadata()
                let type = fieldType(current, i, &field)
                defer { field.freeFunc?(field.name) }
                if let label = field.name, String(cString: label) == name {
                    return field.isStrong ? (current, i - start, type) : nil
                }
            }
            owner = parent
        }
        return nil
    }

    static func child(_ value: Any, _ name: String) -> Any? {
        guard let (owner, index, _) = locate(value, name) else { return nil }
        var label: UnsafePointer<CChar>?
        var free: FreeLabel?
        let result = fieldValue(value, owner, index, &label, &free)
        defer { free?(label) }
        return result
    }
}
