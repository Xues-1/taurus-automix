import UIKit

@MainActor private protocol RetrineQueueRows {
    func rowID(at path: IndexPath) -> String?
}

extension UITableViewDiffableDataSource: RetrineQueueRows {
    fileprivate func rowID(at path: IndexPath) -> String? {
        itemIdentifier(for: path) as? String
    }
}

@objc(SGDJRowBridge) @MainActor public final class DJQueueRowBridge: NSObject {
    @objc(diffableBaseClassForDataSource:)
    public static func diffableBaseClass(for dataSource: AnyObject) -> AnyClass? {
        var current: AnyClass? = object_getClass(dataSource)
        var base: AnyClass?
        while let cls = current, cls is RetrineQueueRows.Type {
            base = cls
            current = class_getSuperclass(cls)
        }
        return base
    }

    @objc(rowIDInTable:atIndexPath:)
    public static func rowID(in table: UITableView, at path: IndexPath) -> String? {
        (table.dataSource as? RetrineQueueRows)?.rowID(at: path)
    }
}
