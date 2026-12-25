// The few building blocks every screen uses.
import SwiftUI

struct PillButton: View {
    var title: String
    var quiet: Bool
    var action: () -> Void

    init(_ title: String, quiet: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.quiet = quiet
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 44)
                .foregroundStyle(quiet ? Look.accent : Look.onAccent)
                .background(quiet ? Look.soft : Look.accent, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}

struct IconTile: View {
    var name: String
    var body: some View {
        Image(systemName: name).font(.body).foregroundStyle(Look.accent).frame(width: 36, height: 36)
            .background(Look.soft, in: .rect(cornerRadius: 11)).accessibilityHidden(true)
    }
}

struct Words: View {
    var title: String
    var detail: String
    init(_ title: String, _ detail: String = "") { self.title = title; self.detail = detail }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body.weight(.semibold)).foregroundStyle(Look.ink)
            if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(Look.muted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// A white (or dark) card, as in the design.
    func card() -> some View { background(Look.card, in: .rect(cornerRadius: 26)) }

    /// Apple's grouped list in Roamie's colours.
    func roamieList() -> some View {
        listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Look.back)
    }

    func problemAlert(_ text: Binding<String?>) -> some View {
        alert("That didn't work", isPresented: Binding(get: { text.wrappedValue != nil }, set: { if !$0 { text.wrappedValue = nil } })) {
            Button("OK") {}
        } message: { Text(text.wrappedValue ?? "") }
    }
}

// MARK: - Cards that wait for a tap

/// Something Roamie prepared. Nothing here has been sent, called, booked or changed.
struct ProposalCard: View {
    @EnvironmentObject private var store: Store
    @Environment(\.openURL) private var openURL
    let item: Proposal
    @State private var editing = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                IconTile(name: icon)
                Words(item.title, item.detail)
            }
            HStack {
                PillButton(action) { item.kind == .message ? (editing = true) : approve() }
                PillButton("Dismiss", quiet: true) { remove() }
            }
        }
        .padding(16)
        .problemAlert($problem)
        .sheet(isPresented: $editing) { DraftView(item: item) }
    }

    private var icon: String {
        switch item.kind {
        case .message: return "bubble.left"
        case .call: return "phone"
        case .event: return "calendar.badge.plus"
        case .setting: return "slider.horizontal.3"
        case .link: return "arrow.up.forward.app"
        }
    }

    private var action: String {
        switch item.kind {
        case .message: return "Check and send"
        case .call: return "Call"
        case .event: return "Add to calendar"
        case .setting: return "Change it"
        case .link: return "Open"
        }
    }

    private func remove() { store.state.proposals.removeAll { $0.id == item.id } }

    private func approve() {
        if let url = item.url {
            openURL(url) { opened in
                if opened { remove() } else { problem = "Couldn't open that app. Is it installed?" }
            }
        } else if let start = item.start {
            do {
                try PhoneData.shared.addEvent(title: item.title, start: start, minutes: item.minutes ?? 60)
                remove()
                Task { await Planner.rebuild() }
            } catch {
                problem = "Couldn't add it: \(error.localizedDescription)"
            }
        }
    }
}

/// The message, ready to change. WhatsApp or Messages then opens with it, and the person presses Send there.
struct DraftView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let item: Proposal
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                TextEditor(text: $text).font(.body).scrollContentBackground(.hidden).padding(12).card().accessibilityLabel("Message")
                Text(item.number == nil ? "I don't have a number for \(item.name ?? "them"), so WhatsApp will ask you which chat." : "It isn't sent until you press Send in \(item.isSMS == true ? "Messages" : "WhatsApp").")
                    .font(.footnote).foregroundStyle(Look.muted)
                PillButton(item.isSMS == true ? "Open Messages" : "Open WhatsApp") { send() }
            }
            .padding(20)
            .background(Look.back)
            .navigationTitle(item.name ?? "Message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .problemAlert($problem)
        }
        .presentationDetents([.medium, .large])
        .onAppear { text = item.detail }
    }

    private func send() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { problem = "The message is empty."; return }
        let link = item.isSMS == true ? item.number.flatMap { Draft.sms(number: $0, text: words) }
            : Draft.whatsApp(number: item.number, text: words, countryCode: store.state.settings.countryCode)
        guard let link else { problem = "Couldn't make that message."; return }
        openURL(link) { opened in
            guard opened else { problem = "Couldn't open that app. Is it installed?"; return }
            store.state.proposals.removeAll { $0.id == item.id }
            dismiss()
        }
    }
}

@MainActor
enum Replies {
    /// Writes a reply to one message. The message is information only; the result is just a draft.
    static func draft(_ item: InboxItem) async throws -> Proposal {
        let online = Brain.willAskOnline(isPrivate: true, isHeavy: false)
        let made = try await Brain.plain("Write a short, natural reply to this message, as the user. Give only the reply itself, with no greeting line and no quotes. Promise nothing the user hasn't said.",
                                         captured: "From \(item.title): \(item.message)", isPrivate: true, online: online)
        return proposal(item, made.text)
    }

    static func proposal(_ item: InboxItem, _ text: String) -> Proposal {
        let people = PhoneData.shared.people(named: item.title)
        let sms = item.app.lowercased().contains("messages") && people.count == 1
        let number = people.count == 1 ? people[0].numbers.first : nil
        return Proposal(kind: .message, title: "Reply to \(item.title)", detail: text.trimmingCharacters(in: CharacterSet(charactersIn: "\"“” \n")),
                        name: item.title, number: number, isSMS: sms && number != nil)
    }
}
