import AppIntents
import SwiftUI
import WidgetKit

@main struct FarsideWidgets: WidgetBundle {
    var body: some Widget { MacsWidget() }
}

struct MacsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "macs", provider: Provider()) { MacsView(macs: $0.macs) }
            .configurationDisplayName("Your Macs")
            .description("Open or wake a Mac.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct Entry: TimelineEntry {
    let date = Date.now
    let macs: [MacEntity]
}

/// The list only changes when the app says so, which reloads the widget.
struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(macs: []) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(macs: MacEntity.all)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(macs: MacEntity.all)], policy: .never))
    }
}

struct MacsView: View {
    let macs: [MacEntity]
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(spacing: 8) {
            if macs.isEmpty {
                Text("Add a Mac in Farside").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            // A small widget has room for two rows, a medium one for three.
            ForEach(macs.prefix(family == .systemSmall ? 2 : 3), id: \.id) { mac in
                HStack(spacing: 8) {
                    Button(intent: ConnectMacIntent(mac)) {
                        Label(mac.name, systemImage: "desktopcomputer").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button(intent: WakeMacIntent(mac)) { Image(systemName: "power") }.accessibilityLabel("Wake \(mac.name)")
                }
                .font(.subheadline.weight(.medium)).buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}
