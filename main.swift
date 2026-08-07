import SwiftUI

// MARK: - Model

struct Zone: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var code: String      // nickname shown as column header
    var tzID: String
    var enabled: Bool = true

    var tz: TimeZone { TimeZone(identifier: tzID) ?? .current }
}

let defaultZones = [
    Zone(code: "SG", tzID: "Asia/Singapore"),
    Zone(code: "IN", tzID: "Asia/Kolkata"),
    Zone(code: "UK", tzID: "Europe/London"),
    Zone(code: "US·CA", tzID: "America/Los_Angeles"),
]

// 7 rows: anchor in the center, 3 hours either side.
let windowOffsets = -3...3

extension Notification.Name {
    static let zonesChanged = Notification.Name("MeetingTimeZonesChanged")
}

final class ZoneStore: ObservableObject {
    static let shared = ZoneStore()

    @Published var zones: [Zone] {
        didSet {
            save()
            NotificationCenter.default.post(name: .zonesChanged, object: nil)
        }
    }

    private static let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MeetingTime", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("zones.json")
    }()

    init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let decoded = try? JSONDecoder().decode([Zone].self, from: data),
           !decoded.isEmpty {
            zones = decoded
        } else {
            zones = defaultZones
        }
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(zones) {
            try? data.write(to: Self.fileURL)
        }
    }
}

// MARK: - Helpers

func floorToHour(_ date: Date) -> Date {
    let interval = date.timeIntervalSinceReferenceDate
    return Date(timeIntervalSinceReferenceDate: (interval / 3600).rounded(.down) * 3600)
}

func shortTime(_ date: Date, tz: TimeZone) -> String {
    let f = DateFormatter()
    f.timeZone = tz
    f.dateFormat = "HH:mm"
    return f.string(from: date)
}

func weekday(_ date: Date, tz: TimeZone) -> String {
    let f = DateFormatter()
    f.timeZone = tz
    f.dateFormat = "EEE"
    return f.string(from: date)
}

// Office hours 9am–5pm green, 8–9am and 5–6pm yellow, otherwise red.
enum OfficeBand {
    case office, edge, off
}

func officeBand(_ date: Date, tz: TimeZone) -> OfficeBand {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = tz
    let c = cal.dateComponents([.hour, .minute], from: date)
    let t = Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60
    if t >= 9 && t < 17 { return .office }
    if (t >= 8 && t < 9) || (t >= 17 && t < 18) { return .edge }
    return .off
}

func officeColor(_ date: Date, tz: TimeZone) -> Color {
    switch officeBand(date, tz: tz) {
    case .office: return .green
    case .edge: return .yellow
    case .off: return .red
    }
}

func officeNSColor(_ date: Date, tz: TimeZone) -> NSColor {
    switch officeBand(date, tz: tz) {
    case .office: return .systemGreen
    case .edge: return .systemYellow
    case .off: return .systemRed
    }
}

// MARK: - Menu bar icon: live 7×N grid of the office-hour colors

final class IconRenderer: ObservableObject {
    @Published var image: NSImage
    private var timer: Timer?
    private var observer: NSObjectProtocol?

    init() {
        image = Self.render()
        let nextHour = floorToHour(Date()).addingTimeInterval(3600)
        let t = Timer(fire: nextHour, interval: 3600, repeats: true) { [weak self] _ in
            self?.image = Self.render()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        observer = NotificationCenter.default.addObserver(
            forName: .zonesChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.image = Self.render()
        }
    }

    deinit {
        timer?.invalidate()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    static func render() -> NSImage {
        let enabled = ZoneStore.shared.zones.filter(\.enabled)
        let anchor = floorToHour(Date())
        let cellW: CGFloat = 4, cellH: CGFloat = 2
        let gapX: CGFloat = 1, gapY: CGFloat = 0.5
        let cols = CGFloat(max(enabled.count, 1))
        let rows = CGFloat(windowOffsets.count)
        let size = NSSize(width: cols * cellW + (cols - 1) * gapX,
                          height: rows * cellH + (rows - 1) * gapY)
        let image = NSImage(size: size, flipped: true) { _ in
            for (r, offset) in windowOffsets.enumerated() {
                let slot = anchor.addingTimeInterval(Double(offset) * 3600)
                for c in 0..<Int(cols) {
                    let color = enabled.isEmpty
                        ? NSColor.systemGray
                        : officeNSColor(slot, tz: enabled[c].tz)
                    (offset == 0 ? color : color.withAlphaComponent(0.75)).setFill()
                    NSBezierPath(roundedRect: NSRect(x: CGFloat(c) * (cellW + gapX),
                                                     y: CGFloat(r) * (cellH + gapY),
                                                     width: cellW, height: cellH),
                                 xRadius: 0.5, yRadius: 0.5).fill()
                }
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}

// MARK: - Scroll wheel → slide the window

final class ScrollHandler: ObservableObject {
    var onStep: ((Int) -> Void)?
    private var acc: CGFloat = 0
    private var monitor: Any?

    init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func handle(_ event: NSEvent) {
        acc += event.scrollingDeltaY
        let threshold: CGFloat = 25
        while acc >= threshold {
            acc -= threshold
            onStep?(-1)
        }
        while acc <= -threshold {
            acc += threshold
            onStep?(1)
        }
    }
}

// MARK: - Views

struct ZoneGrid: View {
    let visible: [Zone]
    let anchor: Date
    let scale: CGFloat

    var body: some View {
        let cellW = 56 * scale
        let cellH = 22 * scale
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                ForEach(visible) { zone in
                    VStack(spacing: 0) {
                        Text(zone.code)
                            .font(.system(size: 10 * scale, weight: .semibold))
                            .lineLimit(1)
                        Text(weekday(anchor, tz: zone.tz))
                            .font(.system(size: 8 * scale))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: cellW)
                }
            }
            ForEach(Array(windowOffsets), id: \.self) { i in
                let slot = anchor.addingTimeInterval(Double(i) * 3600)
                HStack(spacing: 3) {
                    ForEach(visible) { zone in
                        Text(shortTime(slot, tz: zone.tz))
                            .font(.system(size: 10 * scale))
                            .monospacedDigit()
                            .frame(width: cellW, height: cellH)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(officeColor(slot, tz: zone.tz).opacity(i == 0 ? 0.55 : 0.3))
                            )
                            .overlay {
                                if i == 0 {
                                    RoundedRectangle(cornerRadius: 4)
                                        .stroke(Color.primary.opacity(0.4), lineWidth: 1)
                                }
                            }
                    }
                }
            }
        }
    }
}

struct ZoneEditor: View {
    @ObservedObject var store: ZoneStore
    @State private var newName = ""
    @State private var query = ""

    private var matches: [String] {
        guard !query.isEmpty else { return [] }
        let q = query.lowercased()
        return TimeZone.knownTimeZoneIdentifiers
            .filter { $0.replacingOccurrences(of: "_", with: " ").lowercased().contains(q) }
            .prefix(8)
            .map { String($0) }
    }

    private func move(_ zone: Zone, by delta: Int) {
        guard let i = store.zones.firstIndex(where: { $0.id == zone.id }) else { return }
        let j = i + delta
        guard store.zones.indices.contains(j) else { return }
        store.zones.swapAt(i, j)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach($store.zones) { $zone in
                HStack(spacing: 6) {
                    Toggle("", isOn: $zone.enabled)
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                    TextField("Nickname", text: $zone.code)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                    Text(zone.tzID.replacingOccurrences(of: "_", with: " "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button { move(zone, by: -1) } label: {
                        Image(systemName: "chevron.up")
                    }
                    .buttonStyle(.plain)
                    .disabled(store.zones.first?.id == zone.id)
                    Button { move(zone, by: 1) } label: {
                        Image(systemName: "chevron.down")
                    }
                    .buttonStyle(.plain)
                    .disabled(store.zones.last?.id == zone.id)
                    Button {
                        store.zones.removeAll { $0.id == zone.id }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
            }
            Divider()
            Text("Add a zone")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Nickname (optional)", text: $newName)
                .textFieldStyle(.roundedBorder)
            TextField("Search time zone or city…", text: $query)
                .textFieldStyle(.roundedBorder)
            ForEach(matches, id: \.self) { tzID in
                Button {
                    let fallback = tzID.split(separator: "/").last.map {
                        $0.replacingOccurrences(of: "_", with: " ")
                    } ?? tzID
                    let trimmed = newName.trimmingCharacters(in: .whitespaces)
                    store.zones.append(Zone(code: trimmed.isEmpty ? fallback : trimmed, tzID: tzID))
                    newName = ""
                    query = ""
                } label: {
                    HStack {
                        Text(tzID.replacingOccurrences(of: "_", with: " "))
                        Spacer()
                        Image(systemName: "plus.circle")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, 1)
            }
        }
    }
}

struct ContentView: View {
    @ObservedObject private var store = ZoneStore.shared
    @State private var anchor = floorToHour(Date())
    @State private var editing = false
    @StateObject private var scroll = ScrollHandler()
    @AppStorage("fontScale") private var fontScale = 1.0

    var body: some View {
        let scale = CGFloat(fontScale)
        let visible = store.zones.filter(\.enabled)
        let gridWidth = CGFloat(max(visible.count, 1)) * (56 * scale + 3)
        let width = max(340, gridWidth + 30)

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Meeting time")
                    .font(.headline)
                Spacer()
                Button("Now") { anchor = floorToHour(Date()) }
            }
            HStack(spacing: 6) {
                Button {
                    anchor = anchor.addingTimeInterval(-3600)
                } label: {
                    Image(systemName: "chevron.left")
                }
                DatePicker("", selection: $anchor)
                    .datePickerStyle(.stepperField)
                    .labelsHidden()
                Button {
                    anchor = anchor.addingTimeInterval(3600)
                } label: {
                    Image(systemName: "chevron.right")
                }
            }
            Divider()
            if editing {
                ZoneEditor(store: store)
            } else if visible.isEmpty {
                Text("No zones enabled — click Edit to add or enable one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ZoneGrid(visible: visible, anchor: anchor, scale: scale)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            Divider()
            HStack(spacing: 8) {
                Button(editing ? "Done" : "Edit") { editing.toggle() }
                Button("A–") { fontScale = max(0.7, fontScale - 0.1) }
                Button("A+") { fontScale = min(1.8, fontScale + 0.1) }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .controlSize(.small)
            if !editing {
                Text("scroll to slide · 9–17 green · ±1 h yellow")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: width)
        .onAppear {
            anchor = floorToHour(Date())
            scroll.onStep = { step in
                anchor = anchor.addingTimeInterval(Double(step) * 3600)
            }
        }
    }
}

// MARK: - App

@main
struct MeetingTimeApp: App {
    @StateObject private var icon = IconRenderer()

    var body: some Scene {
        MenuBarExtra {
            ContentView()
        } label: {
            Image(nsImage: icon.image)
        }
        .menuBarExtraStyle(.window)
    }
}
