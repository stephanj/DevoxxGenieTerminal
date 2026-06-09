import SwiftUI

struct CommandBlockView: View {
    @ObservedObject var block: CommandBlock
    let onCancel: () -> Void
    let onIntrospect: () -> Void
    @EnvironmentObject private var themeManager: ThemeManager

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header

            if !block.outputText.isEmpty {
                Text(block.outputText.trimmingCharacters(in: .newlines))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(outputColor)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if block.isIntrospecting {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Genie is inspecting this command…")
                        .font(.system(size: 11))
                        .foregroundColor(themeManager.currentTheme.secondaryTextColor)
                }
            } else if let insight = block.insight {
                insightView(insight)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(themeManager.currentTheme.inputBackground.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(borderColor, lineWidth: 1)
        )
    }

    private var header: some View {
        HStack(spacing: 8) {
            statusIcon
                .frame(width: 14, height: 14)

            Text(block.kind == .ai ? "✦ \(block.command)" : "$ \(block.command)")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(.blue)
                .textSelection(.enabled)

            Spacer()

            if let duration = block.durationDescription {
                Text(duration)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(themeManager.currentTheme.secondaryTextColor)
            }

            if block.kind == .shell {
                Button(action: onIntrospect) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11))
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(block.isIntrospecting)
                .help(block.status.isRunning
                      ? "Ask the local model what this command is doing"
                      : "Ask the local model to explain this command's output")
            }

            if block.status.isRunning {
                Button(action: onCancel) {
                    Image(systemName: "stop.circle")
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                }
                .buttonStyle(PlainButtonStyle())
                .help("Stop this command")
            }
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch block.status {
        case .running:
            ProgressView()
                .controlSize(.mini)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(.red)
        case .cancelled:
            Image(systemName: "minus.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(.orange)
        }
    }

    private func insightView(_ insight: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 11))
                .foregroundColor(themeManager.currentTheme.accentColor)
            Text(insight)
                .font(.system(size: 11))
                .foregroundColor(themeManager.currentTheme.textColor)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(themeManager.currentTheme.accentColor.opacity(0.1))
        )
    }

    private var outputColor: Color {
        if case .failed = block.status {
            return .red
        }
        return themeManager.currentTheme.textColor
    }

    private var borderColor: Color {
        block.status.isRunning
            ? themeManager.currentTheme.accentColor.opacity(0.6)
            : themeManager.currentTheme.borderColor
    }
}
