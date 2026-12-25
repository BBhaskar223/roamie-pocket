// Home Screen, Lock Screen, Control Center and the Dynamic Island.
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct RoamieWidgets: WidgetBundle {
    var body: some Widget {
        NextWidget()
        IslandWidget()
        TalkControl()
    }
}

// MARK: - Next up

struct NextEntry: TimelineEntry {
    var date: Date
    var glance: Glance?
    var moment: Glance.Moment? { glance?.now(date) }
}

struct NextProvider: TimelineProvider {
    func placeholder(in context: Context) -> NextEntry {
        NextEntry(date: Date(), glance: Glance(moments: [.init(from: .distantPast, title: "Lunch at 1:00", detail: "In 2 hours")]))
    }

    func getSnapshot(in context: Context, completion: @escaping (NextEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : NextEntry(date: Date(), glance: SharedBox.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NextEntry>) -> Void) {
        let glance = SharedBox.read()
        let now = Date()
        var dates = [now] + (glance?.moments.map(\.from).filter { $0 > now } ?? [])
        if let made = glance?.madeAt { dates.append(max(now, made.addingTimeInterval(36 * 3600))) } // when it gets too old to show
        completion(Timeline(entries: dates.sorted().map { NextEntry(date: $0, glance: glance) }, policy: .after(now.addingTimeInterval(6 * 3600))))
    }
}

struct NextWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "roamie.next", provider: NextProvider()) { entry in
            NextView(entry: entry).containerBackground(Look.card, for: .widget)
        }
        .configurationDisplayName("Roamie")
        .description("What's next, and a way to talk to Roamie.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct NextView: View {
    @Environment(\.widgetFamily) private var family
    var entry: NextEntry

    private var title: String { entry.moment?.title ?? "Ask Roamie" }
    private var detail: String { entry.moment?.detail ?? (entry.glance == nil ? "Tap to talk" : "Open me to catch up") }
    private var mood: Mood { entry.glance?.needsYou == true ? .needsYou : .calm }

    var body: some View {
        switch family {
        case .accessoryInline:
            Text(title).privacySensitive()
        case .accessoryCircular:
            Button(intent: TalkIntent()) {
                ZStack { AccessoryWidgetBackground(); Image(systemName: "mic.fill").font(.title2) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Talk to Roamie")
        case .accessoryRectangular:
            words(.headline, .caption).frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 8) {
                    Face(mood: mood).widgetAccentable()
                    Button(intent: TalkIntent()) {
                        Label("Talk", systemImage: "mic.fill").font(.footnote.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Look.onAccent)
                    .background(Look.accent, in: .capsule)
                }
                .frame(width: 100)
                VStack(alignment: .leading, spacing: 6) {
                    words(.headline, .caption)
                    ForEach((entry.glance?.todos ?? []).prefix(2)) { todo in
                        Button(intent: FinishReminderIntent(todo.id)) {
                            HStack(spacing: 8) {
                                Image(systemName: "circle").font(.title3).foregroundStyle(Look.accent)
                                Text(todo.text).font(.subheadline).lineLimit(1).privacySensitive()
                            }
                            .frame(minHeight: 28)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Finish \(todo.text)")
                    }
                }
                .foregroundStyle(Look.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        default:
            VStack(alignment: .leading) {
                Face(mood: mood).frame(width: 60, height: 60).widgetAccentable()
                Spacer(minLength: 0)
                words(.headline, .caption)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .widgetURL(URL(string: "roamie://chat"))
        }
    }

    private func words(_ big: Font, _ small: Font) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(big).lineLimit(2).foregroundStyle(Look.ink)
            Text(detail).font(small).lineLimit(1).foregroundStyle(Look.muted)
        }
        .privacySensitive()
    }
}

struct TalkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "roamie.talk") {
            ControlWidgetButton(action: TalkIntent()) { Label("Talk to Roamie", systemImage: "mic.fill") }
        }
        .displayName("Talk to Roamie")
    }
}

// MARK: - Dynamic Island

struct IslandWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RoamieActivity.self) { context in
            IslandCard(state: context.state, stale: context.isStale)
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.85))
                .activitySystemActionForegroundColor(Color.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Face(mood: context.state.mood, shadow: false).frame(width: 48, height: 48)
                }
                DynamicIslandExpandedRegion(.center) {
                    IslandWords(state: context.state, stale: context.isStale)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    IslandActions(state: context.state)
                }
            } compactLeading: {
                Face(mood: context.state.mood, shadow: false).frame(width: 26, height: 26)
            } compactTrailing: {
                IslandShort(state: context.state)
            } minimal: {
                Face(mood: context.state.mood, shadow: false).frame(width: 24, height: 24)
            }
            .keylineTint(Look.glow)
            .widgetURL(URL(string: [.order, .review].contains(context.state.buttons) ? "roamie://basket" : "roamie://chat"))
        }
    }
}

struct IslandShort: View {
    var state: RoamieActivity.ContentState
    var body: some View {
        switch state.mood {
        case .listening: Image(systemName: "waveform").foregroundStyle(Look.glow).accessibilityLabel("Listening")
        case .calm: Image(systemName: "mic.fill").foregroundStyle(Look.glow).accessibilityLabel("Ready")
        case .needsYou where state.short.isEmpty: Image(systemName: "hand.tap.fill").foregroundStyle(Look.glow).accessibilityLabel("Waiting for you")
        case .done where state.short.isEmpty: Image(systemName: "checkmark").foregroundStyle(Look.glow).accessibilityLabel("Done")
        default: Text(state.short).font(.caption.weight(.semibold)).foregroundStyle(Look.glow).lineLimit(1)
        }
    }
}

struct IslandWords: View {
    var state: RoamieActivity.ContentState
    var stale: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.title).font(.headline).lineLimit(1).foregroundStyle(.white)
            Text(stale ? "Open Roamie to see where this got to" : state.detail).font(.subheadline).lineLimit(2).foregroundStyle(.white.opacity(0.75))
        }
        .privacySensitive()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct IslandActions: View {
    var state: RoamieActivity.ContentState
    var body: some View {
        VStack(spacing: 10) {
            if let progress = state.progress { ProgressView(value: min(max(progress, 0), 1)).tint(Look.glow) }
            switch state.buttons {
            case .none: EmptyView()
            case .stop: pair(StopIntent(), "Stop", OpenChatIntent(), "Open")
            case .listening: pair(StopIntent(), "Cancel", FinishTalkingIntent(), "Done")
            case .review:
                Button(intent: OpenBasketIntent()) { Text("Review").frame(maxWidth: .infinity, minHeight: 40) }
                    .buttonStyle(.plain).font(.subheadline.weight(.semibold))
                    .foregroundStyle(Look.onGlow).background(Look.glow, in: .capsule)
            case .talk: pair(OpenChatIntent(), "Open", TalkIntent(), "Talk")
            case .order: pair(OpenBasketIntent(), "Review", PlaceOrderIntent(), "Place order")
            }
        }
    }

    private func pair(_ quiet: some AppIntent, _ first: String, _ main: some AppIntent, _ second: String) -> some View {
        HStack(spacing: 8) {
            Button(intent: quiet) { Text(first).frame(maxWidth: .infinity, minHeight: 40) }
                .foregroundStyle(.white).background(.white.opacity(0.16), in: .capsule)
            Button(intent: main) { Text(second).frame(maxWidth: .infinity, minHeight: 40) }
                .foregroundStyle(Look.onGlow).background(Look.glow, in: .capsule)
        }
        .buttonStyle(.plain)
        .font(.subheadline.weight(.semibold))
    }
}

struct IslandCard: View {
    var state: RoamieActivity.ContentState
    var stale: Bool
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Face(mood: state.mood, shadow: false).frame(width: 48, height: 48)
                IslandWords(state: state, stale: stale)
            }
            IslandActions(state: state)
        }
    }
}
