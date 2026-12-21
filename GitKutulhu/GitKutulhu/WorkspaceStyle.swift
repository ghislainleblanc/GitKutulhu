import SwiftUI

struct BranchBadge: View {
    let name: String
    var color = Color.accentColor

    var body: some View {
        Label { Text(verbatim: name) } icon: { Image(systemName: "arrow.triangle.branch") }
            .font(.system(size: 10, weight: .medium)).foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
    }
}

struct ChangeCount: View {
    let additions: Int
    let deletions: Int

    var body: some View {
        HStack(spacing: 8) {
            Text("+\(additions.formatted())").foregroundStyle(.green)

            Text("−\(deletions.formatted())").foregroundStyle(.red.opacity(0.9))
        }.font(.system(.caption2, design: .monospaced))
    }
}
