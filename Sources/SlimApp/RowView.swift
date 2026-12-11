import SwiftUI
import SlimCore

/// One file in the list: its name, what is happening to it, and a short report when it is picked.
struct RowView: View {
    let row: Row
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(row.input.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                Text(row.statusText)
                    .foregroundStyle(statusColor)
                    .monospacedDigit()
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
            }
            if case .working = row.state {
                if let fraction = row.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            if isSelected, let report = row.report {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(report.plainSummary(), id: \.self) { line in
                        Text(line).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 7).fill(isSelected ? Color.accentColor.opacity(0.13) : Color.clear))
        .contentShape(Rectangle())
    }

    private var statusColor: Color {
        switch row.state {
        case .done: return .primary
        case .failed: return .red
        default: return .secondary
        }
    }
}
