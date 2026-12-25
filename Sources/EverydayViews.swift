// The basket, busy replies, and what Roamie can do.
import SwiftUI

struct BasketView: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var shopper = Shopper.shared
    @State private var adding = false
    @State private var wanted = ""

    private var doubt: OrderRecord? { store.state.orders.last { $0.state == .unsure || $0.state == .sending } }

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    Buddy(mood: shopper.busy ? .thinking : store.state.basket == nil ? .calm : .needsYou).frame(width: 72, height: 72)
                    Words(store.state.basket == nil ? "Your basket is empty." : "Ready to check.", "Nothing is bought until you tap.")
                }
                .listRowBackground(Color.clear)
            }
            if let news = shopper.news { Text(news).listRowBackground(Look.soft) }
            if let problem = shopper.problem { Text(problem).foregroundStyle(Look.warning).listRowBackground(Look.card) }
            if let doubt, !shopper.busy {
                Section("Did this order go through?") {
                    Words(doubt.items.joined(separator: ", "), "\(Money.show(doubt.total)), \(Toolkit.stamp(doubt.sentAt))")
                    Button("Check with Swiggy again") { Task { await shopper.settle() } }
                    Button("I looked: it was ordered") { shopper.decide(doubt, placed: true) }
                    Button("I looked: it wasn't ordered") { shopper.decide(doubt, placed: false) }
                }
                .listRowBackground(Look.card)
            }
            if let basket = store.state.basket { contents(basket) }
            Button("Add something", systemImage: "plus") { wanted = ""; adding = true }.listRowBackground(Look.card)
            if store.state.orders.contains(where: { $0.state == .placed }) {
                Button("Where's my last order?") { Task { await shopper.track() } }.listRowBackground(Look.card)
            }
        }
        .roamieList()
        .disabled(shopper.busy)
        .navigationTitle("Instamart basket")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom) { if let basket = store.state.basket, let total = basket.total, doubt == nil { order(basket, total) } }
        .refreshable { await shopper.refresh() }
        .task { await shopper.refresh(); markShown() }
        .onChange(of: store.state.basket) { _, _ in markShown() }
        .alert("Add to basket", isPresented: $adding) {
            TextField("2 milk, bread", text: $wanted)
            Button("Find it") { fill() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func markShown() { if let basket = store.state.basket { shopper.shown(basket) } }

    private func fill() {
        let list = wanted
        Task {
            let said = await Work.shared.run("Filling your basket") { await shopper.fill(list) }
            Island.shared.hide()
            if shopper.problem == nil { shopper.news = said }
        }
    }

    @ViewBuilder private func contents(_ basket: Basket) -> some View {
        Section {
            ForEach(basket.items) { item in
                HStack {
                    Words(item.name, item.available ? item.size : "Out of stock")
                    Stepper(value: Binding(get: { item.quantity }, set: { count in Task { await shopper.setCount(item, count) } }), in: 0...(item.most ?? 10)) {
                        Text("\(item.quantity)").monospacedDigit()
                    }
                    .fixedSize()
                    .accessibilityLabel("\(item.name), \(item.quantity)")
                    Text(item.price.map(Money.show) ?? "").monospacedDigit().frame(minWidth: 52, alignment: .trailing)
                }
            }
        }
        .listRowBackground(Look.card)
        Section {
            Menu {
                ForEach(shopper.addresses) { place in Button("\(place.name): \(place.line)") { Task { await shopper.deliver(to: place) } } }
            } label: { LabeledContent("Deliver to") { Text(basket.address.isEmpty ? "Choose" : basket.address).multilineTextAlignment(.trailing) } }
            LabeledContent("Pay with", value: basket.takesCash ? "Cash on delivery" : "Not available here")
            Link("Pay another way in Swiggy", destination: URL(string: "https://www.swiggy.com/instamart")!)
        }
        .listRowBackground(Look.card)
        Section {
            ForEach(Array(basket.lines.enumerated()), id: \.offset) { _, line in LabeledContent(line.label, value: line.value) }
            LabeledContent { Text(basket.total.map(Money.show) ?? "Unknown").bold() } label: { Text("Total").bold() }
            if let warning = basket.warning { Text(warning).foregroundStyle(Look.warning) }
        } footer: { Text("Read from Swiggy at \(Brief.time(basket.readAt)).") }
            .listRowBackground(Look.card)
    }

    private func order(_ basket: Basket, _ total: Int) -> some View {
        Button { Task { await shopper.placeOrder() } } label: {
            Text(shopper.busy ? "Checking" : "Place order, \(Money.show(total))").font(.headline).frame(maxWidth: .infinity, minHeight: 54)
                .foregroundStyle(Look.onAccent).background(Look.accent, in: .capsule)
        }
        .buttonStyle(.plain)
        .disabled(shopper.busy || !basket.takesCash)
        .padding(.horizontal, 20).padding(.vertical, 8)
    }
}

// MARK: - When I'm busy

struct BusyView: View {
    @EnvironmentObject private var store: Store
    @State private var adding = false
    @State private var editing = false
    @State private var text = ""

    private var isOn: Binding<Bool> {
        Binding(get: { store.state.busy.isOn() }, set: { store.state.busy.until = $0 ? Date().addingTimeInterval(3600) : nil })
    }

    private var until: Binding<Date> {
        Binding(get: { store.state.busy.until ?? Date() }, set: { store.state.busy.until = Busy.end($0) })
    }

    var body: some View {
        List {
            Section {
                Toggle(isOn: isOn) { Words("Reply for me", store.state.busy.isOn() ? "On" : "Off") }
                if store.state.busy.isOn() {
                    DatePicker("Until", selection: until, in: Date()...Date().addingTimeInterval(Busy.longest))
                }
            }
            .listRowBackground(Look.card)
            Section("If they call and I miss it, send") {
                Text(store.state.busy.message)
                Button("Change message") { text = store.state.busy.message; editing = true }
            }
            .listRowBackground(Look.card)
            Section {
                ForEach(store.state.busy.people, id: \.self) { Text($0) }
                    .onDelete { store.state.busy.people.remove(atOffsets: $0) }
                Button("Add someone", systemImage: "plus") { text = ""; adding = true }
            } header: { Text("Only these people") } footer: {
                Text("One reply per person each hour. Type the name exactly as WhatsApp shows it. Each person also needs an automation: see Settings, Connect my apps.")
            }
            .listRowBackground(Look.card)
            Section {
                ForEach(store.state.busy.log.reversed()) { entry in
                    Words(entry.replied ? "Sent to Shortcuts for \(entry.name)" : "\(entry.name) called", "\(Toolkit.stamp(entry.at))\(entry.replied ? "" : ", not on your list, or replied to already")")
                }
                if store.state.busy.log.isEmpty { Text("No missed calls yet.").foregroundStyle(Look.muted) }
            } header: { Text("Lately") } footer: { Text("Shortcuts does the sending, so check WhatsApp to be sure it went.") }
                .listRowBackground(Look.card)
        }
        .roamieList()
        .navigationTitle("When I'm busy")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Your message", isPresented: $editing) {
            TextField("Message", text: $text)
            Button("Save") {
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !words.isEmpty { store.state.busy.message = words }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Who?", isPresented: $adding) {
            TextField("Name in WhatsApp", text: $text)
            Button("Add") {
                let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty, !store.state.busy.people.contains(where: { Busy.same($0, name) }) { store.state.busy.people.append(name) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - What Roamie can do

struct CanDoView: View {
    @State private var task = ""

    var body: some View {
        List {
            Section("Does it, after your OK") {
                row("bag", "Order groceries", "Swiggy Instamart, cash on delivery")
                row("phone", "Tell friends you're busy", "After a missed call, only people you pick")
                row("slider.horizontal.3", "Change phone settings", "With your \(PhoneControl.shortcut) shortcut")
                row("folder", "Tidy a folder", "One you pick, with Undo")
                row("doc.text", "Summaries and PDFs", "From links, photos, PDFs and our chat")
            }
            .listRowBackground(Look.card)
            Section("Just say it") {
                row("arrow.up.forward.app", "Open Zepto", "Opens the app straight away")
                row("bubble.left", "Message Sam saying hi", "WhatsApp opens with it written. You press Send")
                row("phone", "Call Mum", "You confirm the call")
                row("bell", "Remind me to stretch in 10 minutes", "Saved, with a notification")
                row("bag", "Add biscuits to my Zepto", "Zepto opens at biscuits. You tap Add")
            }
            .listRowBackground(Look.card)
            Section("Gets it ready, you finish") {
                row("magnifyingglass", "Shop on Blinkit, Zepto and Amazon", "Opens at your item")
                row("bubble.left", "Write messages", "WhatsApp opens with the text")
                row("map", "Get somewhere", "Maps opens with the route")
            }
            .listRowBackground(Look.card)
            Section {
                TextField("What should it do?", text: $task, axis: .vertical).lineLimit(2...6)
                ShareLink("Hand to my Mac", item: Elsewhere.macTask(task)).disabled(task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: { Text("With a Mac: any other app") } footer: {
                Text("Sends a clear task for a computer-control agent working in iPhone Mirroring. The Mac must be awake and near your locked iPhone, and you should watch.")
            }
            .listRowBackground(Look.card)
            Section("iOS doesn't let any app") {
                Text("Open WhatsApp's or Messages' stored chats.")
                Text("See who is calling, read call history or listen to calls.")
                Text("Tap around inside other apps, or watch the screen all day.")
                Text("Change passcodes, Face ID, accounts, VPN or privacy settings.")
            }
            .listRowBackground(Look.card)
        }
        .roamieList()
        .navigationTitle("What Roamie can do")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 12) { IconTile(name: icon); Words(title, detail) }
    }
}
