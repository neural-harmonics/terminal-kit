import SwiftUI
import TerminalCore
import TerminalRuntime

/// Read-only snapshots never claim control or subscribe to the byte stream.
public struct LivePanePreview: View {
    private let record: TerminalRecord
    private let style: PaneStyle

    public init(record: TerminalRecord, style: PaneStyle) {
        self.record = record
        self.style = style
    }

    public var body: some View {
        // Only a replacement session should discard the grid and its subscription.
        SessionPreview(record: record, style: style).id(record.secret)
    }
}

private struct SessionPreview: View {
    let record: TerminalRecord
    let style: PaneStyle
    @State private var frame: TerminalFrame?
    @State private var unavailable = false

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(nsColor: ShellPalette.color(style.palette.background))
                if let frame {
                    let preview = PanePreview(frame: frame, style: style)
                    let size = preview.terminal.frame.size
                    preview.id(PanePreviewKey(frame: frame, style: style))
                        .frame(width: size.width, height: size.height)
                        .scaleEffect(min(geometry.size.width / max(1, size.width), geometry.size.height / max(1, size.height)))
                        .allowsHitTesting(false)
                } else if unavailable {
                    Image(systemName: "terminal").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }.frame(width: geometry.size.width, height: geometry.size.height).clipped()
        }
        .task {
            unavailable = false
            do {
                let client = try TerminalClient(record, preview: true)
                try await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        let packet = try await Task.detached { try client.receive() }.value
                        try Task.checkCancellation()
                        if let snapshot = packet.terminalFrame, snapshot != frame { frame = snapshot }
                    }
                } onCancel: { client.cancel() }
            } catch {
                if !Task.isCancelled { frame = nil; unavailable = true }
            }
        }
    }
}
