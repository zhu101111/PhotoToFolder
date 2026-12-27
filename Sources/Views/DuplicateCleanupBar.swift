import SwiftUI

struct DuplicateScanSettings: View {
    let location: String
    let mode: String
    @Binding var expanded: Bool
    let rescan: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button {
                expanded.toggle()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(location).font(.headline).foregroundStyle(MediaTheme.ink)
                            .lineLimit(1).truncationMode(.middle)
                        Text("\(mode) · \(expanded ? "收起设置" : "扫描设置")")
                            .font(.caption).foregroundStyle(MediaTheme.teal)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtleRowButtonStyle())
            if !expanded {
                Button("重新扫描", action: rescan)
                    .font(.subheadline.weight(.medium)).buttonStyle(.bordered)
            }
        }
    }
}

/// Compute the displayed total and the deletion guard from the same scan.
struct DuplicateCleanupSelection {
    private(set) var count = 0
    private(set) var bytes: Int64 = 0
    private(set) var blockedGroup: Int?
    private(set) var isCurrent = false
    var canClean: Bool { isCurrent && count > 0 && blockedGroup == nil }

    init(_ result: DuplicateScanResult, selected: Set<String>) {
        self.init(groups: result.groups, selected: selected, items: \.items,
                  size: \.fileSize, protectFirst: { _ in false })
    }

    init(_ result: FolderDuplicateScanner.Scan, selected: Set<String>) {
        self.init(groups: result.groups, selected: selected, items: \.items,
                  size: \.size, protectFirst: \.isResized)
    }

    private init<Group, Item: Identifiable>(groups: [Group], selected: Set<String>,
        items: (Group) -> [Item], size: (Item) -> Int64, protectFirst: (Group) -> Bool) where Item.ID == String {
        for (index, group) in groups.enumerated() {
            let files = items(group)
            var marked = 0
            for file in files where selected.contains(file.id) {
                marked += 1
                bytes += max(0, size(file))
            }
            count += marked
            if blockedGroup == nil, let first = files.first,
               marked == files.count || (protectFirst(group) && selected.contains(first.id)) {
                blockedGroup = index + 1
            }
        }
        isCurrent = count == selected.count
    }
}

struct DuplicateCleanupBar: View {
    let selection: DuplicateCleanupSelection
    let isDeleting: Bool
    var permanent = false
    let requestCleanup: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        layout {
            VStack(alignment: .leading, spacing: 3) {
                Label("已选 \(selection.count) 项", systemImage: selection.canClean ? "checkmark.circle.fill" : "circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MediaTheme.ink)
                if let number = selection.blockedGroup {
                    Text("第 \(number) 组须保留一份").foregroundStyle(.red)
                } else if !selection.isCurrent {
                    Text("文件已变更，请重新扫描").foregroundStyle(.red)
                } else if selection.count == 0 {
                    Text("请勾选要清理的副本").foregroundStyle(.secondary)
                } else {
                    let size = ByteCountFormatter.string(fromByteCount: selection.bytes, countStyle: .file)
                    Text(permanent ? "永久删除 · \(size)" : "移至最近删除 · \(size)")
                        .foregroundStyle(permanent ? MediaTheme.orange : MediaTheme.muted)
                }
            }
            .font(.caption).monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(role: .destructive) {
                AppHaptics.mediumAction()
                requestCleanup()
            } label: {
                Label(isDeleting ? "清理中…" : "清理选中项", systemImage: "trash")
                    .font(.headline)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .frame(maxWidth: typeSize >= .xxLarge ? .infinity : nil)
            }
            .buttonStyle(MediaActionStyle(tint: MediaTheme.destructiveFill))
            .disabled(!selection.canClean || isDeleting)
            .accessibilityIdentifier("duplicates.cleanup")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .fixedSize(horizontal: false, vertical: true)
        .actionBarSurface()
        .overlay(alignment: .top) { MediaHairlineDivider() }
    }
}
