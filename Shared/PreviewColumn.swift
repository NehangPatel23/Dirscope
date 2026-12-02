import Foundation

enum PreviewColumn: String, CaseIterable, Identifiable {
    case preview
    case name
    case dateModified
    case dateCreated
    case dateLastOpened
    case dateAdded
    case size
    case kind
    case dimensions
    case tags
    case owner
    case permissions
    case symlink

    var id: String { rawValue }

    var title: String {
        switch self {
        case .preview: return "Preview"
        case .name: return "Name"
        case .dateModified: return "Modified"
        case .dateCreated: return "Created"
        case .dateLastOpened: return "Last Opened"
        case .dateAdded: return "Added"
        case .size: return "Size"
        case .kind: return "Type"
        case .dimensions: return "Resolution"
        case .tags: return "Tags"
        case .owner: return "Owner"
        case .permissions: return "Permissions"
        case .symlink: return "Symlink"
        }
    }

    var defaultWidth: CGFloat {
        switch self {
        case .preview: return 52
        case .name: return 240
        case .dateModified, .dateCreated, .dateLastOpened, .dateAdded: return 148
        case .size: return 80
        case .kind: return 120
        case .dimensions: return 110
        case .tags: return 140
        case .owner: return 100
        case .permissions: return 100
        case .symlink: return 160
        }
    }

    var isOptional: Bool { self != .name }

    static let defaultVisible: [PreviewColumn] = [.name, .dateModified, .size, .kind]

    static var toggleable: [PreviewColumn] { allCases.filter { $0.isOptional && $0 != .preview } }
}

enum ColumnPreset: String, CaseIterable, Identifiable {
    case `default`
    case photos
    case code
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .default: return "Default"
        case .photos: return "Photos"
        case .code: return "Code"
        case .all: return "All"
        }
    }

    var columns: [PreviewColumn] {
        switch self {
        case .default:
            return PreviewColumn.defaultVisible
        case .photos:
            return [.name, .dimensions, .size]
        case .code:
            return [.name, .kind, .dateModified]
        case .all:
            return PreviewColumn.toggleable.reduce(into: [PreviewColumn.name]) { result, column in
                result.append(column)
            }
        }
    }
}
