import Foundation

struct FolderCompareChangedItem: Equatable {
    let name: String
    let leftSize: Int64?
    let rightSize: Int64?
    let leftDate: Date?
    let rightDate: Date?
}

struct FolderCompareResult: Equatable {
    let added: [String]
    let removed: [String]
    let changed: [FolderCompareChangedItem]
}

enum FolderCompareEngine {
    private static let maxChildren = 5000

    static func compare(left: URL, right: URL) -> FolderCompareResult? {
        let fm = FileManager.default
        var isLeftDir: ObjCBool = false
        var isRightDir: ObjCBool = false
        guard fm.fileExists(atPath: left.path, isDirectory: &isLeftDir), isLeftDir.boolValue,
              fm.fileExists(atPath: right.path, isDirectory: &isRightDir), isRightDir.boolValue else {
            return nil
        }

        let leftMap = childMap(at: left)
        let rightMap = childMap(at: right)
        guard leftMap != nil, rightMap != nil else { return nil }

        let leftNames = Set(leftMap!.keys)
        let rightNames = Set(rightMap!.keys)

        let added = rightNames.subtracting(leftNames).sorted()
        let removed = leftNames.subtracting(rightNames).sorted()

        var changed: [FolderCompareChangedItem] = []
        for name in leftNames.intersection(rightNames).sorted() {
            let lhs = leftMap![name]!
            let rhs = rightMap![name]!
            let sizeChanged = lhs.size != rhs.size
            let dateChanged = lhs.modDate != rhs.modDate
            if sizeChanged || dateChanged {
                changed.append(FolderCompareChangedItem(
                    name: name,
                    leftSize: lhs.size,
                    rightSize: rhs.size,
                    leftDate: lhs.modDate,
                    rightDate: rhs.modDate
                ))
            }
        }

        return FolderCompareResult(added: added, removed: removed, changed: changed)
    }

    private struct ChildInfo {
        let size: Int64?
        let modDate: Date?
    }

    private static func childMap(at url: URL) -> [String: ChildInfo]? {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let capped = Array(children.prefix(maxChildren))
        var map: [String: ChildInfo] = [:]
        map.reserveCapacity(capped.count)
        for child in capped {
            let values = try? child.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
            let isDir = values?.isDirectory ?? false
            let size: Int64? = isDir ? nil : Int64(values?.fileSize ?? 0)
            map[child.lastPathComponent] = ChildInfo(size: size, modDate: values?.contentModificationDate)
        }
        return map
    }
}