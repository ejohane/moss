import SwiftUI
import MossCore

/// Notes folder, AI provider per profile (Work and Home), hotkey, calendar access, command line tool.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var config = MossConfig()
    @State private var apiKey = ""
    @State private var calendarOn = CalendarSync.enabled
    @State private var cliMessage: String?
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                Text("Settings").font(Theme.sans(24, .bold)).tracking(-0.4).padding(.top, 18)

                section("Notes folder") {
                    HStack {
                        Text((model.vaultPath ?? "none").replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(Theme.mono(13))
                        Spacer()
                        Button("Change…") { if let url = FolderPicker.choose() { model.open(url); load() } }.buttonStyle(QuietButton())
                    }
                    Text("Plain Markdown files. Moss keeps its index, AI notes and action log in a hidden .moss folder beside them.")
                        .font(Theme.sans(12)).foregroundStyle(Theme.bark)
                }

                section("Profile and AI") {
                    Picker("", selection: $config.profile) {
                        Text("Work").tag(Profile.work)
                        Text("Home").tag(Profile.home)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 220)
                    Picker("Provider", selection: Binding(get: { config.active.provider }, set: { config.active.provider = $0 })) {
                        ForEach(config.profile == .work ? [ProviderKind.copilot, .off] : ProviderKind.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .frame(width: 320)
                    if config.active.provider != .copilot && config.active.provider != .off {
                        TextField("Model (blank for default)", text: Binding(get: { config.active.model }, set: { config.active.model = $0 }))
                            .textFieldStyle(.roundedBorder).frame(width: 320)
                    }
                    if [.openai, .ollama].contains(config.active.provider) {
                        TextField("Endpoint (blank for default)", text: Binding(get: { config.active.endpoint }, set: { config.active.endpoint = $0 }))
                            .textFieldStyle(.roundedBorder).frame(width: 320)
                    }
                    if [.anthropic, .openai].contains(config.active.provider) {
                        SecureField("API key (stored in your Keychain)", text: $apiKey).textFieldStyle(.roundedBorder).frame(width: 320)
                    }
                    Text(config.profile == .work
                         ? "Work uses GitHub Copilot through the Copilot CLI, signed in with your GitHub account, and nothing else. Moss refuses any other provider while Work is on."
                         : "Home can use Anthropic, OpenAI, or a local model through Ollama. Search always runs on this Mac.")
                        .font(Theme.sans(12)).foregroundStyle(Theme.bark).fixedSize(horizontal: false, vertical: true)
                    Toggle("Let Moss file, link and suggest in the background", isOn: $config.gardener).toggleStyle(.checkbox)
                    HStack(spacing: 10) {
                        Button("Save") { save() }.buttonStyle(QuietButton(filled: true))
                        Button(testing ? "Testing…" : "Test connection") { Task { await test() } }.buttonStyle(QuietButton()).disabled(testing)
                        if let testResult { Text(testResult).font(Theme.sans(12)).foregroundStyle(testResult.hasPrefix("✓") ? Theme.moss : Theme.bark).lineLimit(2) }
                    }
                }

                section("Calendar") {
                    Toggle("Read today's meetings from Apple Calendar", isOn: $calendarOn)
                        .toggleStyle(.checkbox)
                        .onChange(of: calendarOn) { _, on in Task { await setCalendar(on) } }
                    Text(calendarStatusText).font(Theme.sans(12)).foregroundStyle(Theme.bark)
                }

                section("Jot hotkey") {
                    TextField("option+space", text: $config.hotkey).textFieldStyle(.roundedBorder).frame(width: 200)
                    Text("Opens the jot line from any app. Examples: option+space, control+option+j.").font(Theme.sans(12)).foregroundStyle(Theme.bark)
                }

                section("Command line") {
                    HStack {
                        Button("Install moss command") {
                            switch CLIInstaller.install() {
                            case .success(let r): cliMessage = "✓ Linked \(r.link.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))" + (r.onPath ? "" : ". Add ~/.local/bin to your PATH.")
                            case .failure(let e): cliMessage = e.localizedDescription
                            }
                        }.buttonStyle(QuietButton())
                        if let cliMessage { Text(cliMessage).font(Theme.sans(12)).foregroundStyle(Theme.bark) }
                    }
                    Text("Lets Copilot and other agents drive Moss: moss jot, moss today --json, moss meetings import, moss undo.")
                        .font(Theme.sans(12)).foregroundStyle(Theme.bark)
                }
            }
            .padding(.horizontal, 32).padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.paper)
        .onAppear(perform: load)
        .onChange(of: config.profile) { _, _ in loadKey() }
        .onChange(of: config.active.provider) { _, _ in loadKey() }
    }

    func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: title.lowercased())
            content()
        }
    }

    var calendarStatusText: String {
        switch model.calendarStatus {
        case .denied: return "macOS has not given Moss calendar access. Allow it in System Settings ▸ Privacy & Security ▸ Calendars, or use screenshot import."
        case .synced(let n): return "Synced \(n) event\(n == 1 ? "" : "s") today. Read only: Moss never writes to your calendar."
        case .off: return "Off. Drop a screenshot of your calendar on Today to fill in your day."
        case .unknown: return "Read only. Works with any calendar account set up in macOS."
        }
    }

    func load() {
        if let m = model.moss { config = m.config }
        loadKey()
    }

    func loadKey() {
        let account = config.active.provider.rawValue
        apiKey = [ProviderKind.anthropic, .openai].contains(config.active.provider) ? (Keychain.read(account) ?? "") : ""
    }

    func save() {
        guard let m = model.moss else { return }
        if [.anthropic, .openai].contains(config.active.provider) { Keychain.write(config.active.provider.rawValue, apiKey) }
        do {
            try m.saveConfig(config)
            model.gardener = Gardener(moss: m)
            model.aiLabel = model.gardener?.provider?.label ?? "off"
            testResult = "Saved. AI: \(model.aiLabel)"
            NotificationCenter.default.post(name: .mossConfigChanged, object: nil)
        } catch { testResult = error.localizedDescription }
    }

    func test() async {
        save()
        guard let p = model.gardener?.provider else { testResult = "AI is off for this profile"; return }
        testing = true
        defer { testing = false }
        do {
            let r = try await p.complete(system: "Reply with the single word: ready", prompt: "Are you there?")
            testResult = "✓ \(p.label) replied: \(r.prefix(40))"
        } catch { testResult = error.localizedDescription }
    }

    func setCalendar(_ on: Bool) async {
        CalendarSync.enabled = on
        if on { _ = await model.calendar.requestAccess() }
        await model.syncCalendar()
    }
}

extension Notification.Name {
    static let mossConfigChanged = Notification.Name("mossConfigChanged")
}
