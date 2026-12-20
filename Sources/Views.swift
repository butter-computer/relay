import SwiftUI
import AppKit

let lilac = Color(red: 0.74, green: 0.70, blue: 1)
private let dim = Color(white: 0.63)
private let surface = Color.white.opacity(0.075)
private let stamp: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .abbreviated
    return f
}()

struct AppIcon: View {
    let client: Client
    var size: CGFloat = 32
    private static let icons: [Client: NSImage] = {
        var result = [Client: NSImage]()
        for client in Client.allCases {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: client.bundle) {
                let product = app.appendingPathComponent("Contents/Resources/icon-codex-light.png")
                let icon = (client == .codex ? NSImage(contentsOf: product) : nil) ?? NSWorkspace.shared.icon(forFile: app.path)
                icon.size = NSSize(width: 128, height: 128)
                result[client] = icon
            }
        }
        return result
    }()
    var body: some View {
        Group {
            if let icon = Self.icons[client] {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: client == .codex ? "terminal.fill" : "sun.max.fill").resizable().scaledToFit()
            }
        }.frame(width: size, height: size).accessibilityLabel(client.rawValue)
    }
}

private struct CircleButton: View {
    let name: String
    let help: String
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(over ? .white : dim).frame(width: 26, height: 26)
                .background(Color.white.opacity(over ? 0.16 : 0.07), in: Circle())
        }.help(help).accessibilityLabel(help).onHover { over = $0 }
    }
}

private struct ChatRow: View {
    let chat: Chat
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AppIcon(client: chat.source, size: 35)
                VStack(alignment: .leading, spacing: 4) {
                    Text(chat.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    HStack(spacing: 5) {
                        Text(chat.project).lineLimit(1).truncationMode(.middle)
                        Text("·")
                        Text(stamp.localizedString(for: chat.date, relativeTo: Date())).fixedSize()
                    }.foregroundStyle(dim).font(.system(size: 11.5))
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(over ? lilac : Color(white: 0.4))
            }.padding(.horizontal, 10).frame(height: 54)
                .background(over ? surface : .clear, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }.onHover { over = $0 }.help("Copy \(chat.title) to \(chat.source.other.rawValue)")
    }
}

struct RelayView: View {
    @ObservedObject var model: Model
    @FocusState private var searching: Bool
    @State private var menu = false
    @State private var match = Sidebar.enabled
    var body: some View {
        NotchShell(model: model) {
            if model.page.compact {
                TransferStatus(model: model)
            } else if model.page == .library {
                VStack(spacing: 0) {
                    header
                    if let notice = model.notice {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle")
                            VStack(alignment: .leading, spacing: 6) {
                                Text(notice).fixedSize(horizontal: false, vertical: true)
                                if model.needsFolder {
                                    Button("Choose project folder…", action: model.chooseFolder).foregroundStyle(lilac)
                                }
                                if model.needsAccess {
                                    Button("Enable sidebar matching") {
                                        match = true
                                        Sidebar.requestAccess()
                                        model.notice = nil
                                    }.foregroundStyle(lilac)
                                }
                            }
                            Spacer(minLength: 0)
                            Button { model.notice = nil } label: { Image(systemName: "xmark") }
                        }.font(.system(size: 12)).foregroundStyle(.orange).padding(.horizontal, 20).padding(.bottom, 10)
                    }
                    library
                }
            }
        }
        .foregroundStyle(.white).buttonStyle(.plain).preferredColorScheme(.dark)
    }

    var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "arrow.left.arrow.right").font(.system(size: 16, weight: .bold)).foregroundStyle(lilac)
            Text("Relay").font(.system(size: 17, weight: .semibold))
            Spacer()
            CircleButton(name: "arrow.clockwise", help: "Refresh chats") { model.refresh() }
            CircleButton(name: "ellipsis", help: "Options") { menu.toggle() }
                .popover(isPresented: $menu, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Relay 1.4").font(.headline)
                        Text("Drag a local chat link, or select a recent chat. Relay copies the text into a new session. The original stays in place.")
                            .frame(width: 225, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        Divider()
                        Toggle("Match sidebar titles", isOn: $match)
                            .toggleStyle(.switch).controlSize(.small)
                            .onChange(of: match) { _, value in
                                Sidebar.enabled = value
                                if value && !Sidebar.ready { Sidebar.requestAccess() }
                            }
                        if match && !Sidebar.ready {
                            Button("Allow Accessibility…") { Sidebar.requestAccess() }.foregroundStyle(lilac)
                        }
                        Text("Reads the row under the pointer when you press in Codex or Claude. Dropping a matched chat starts the copy.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Divider()
                        Button("Quit Relay") { NSApp.terminate(nil) }.keyboardShortcut("q")
                    }.padding(16).frame(width: 258)
                }
            CircleButton(name: "xmark", help: "Close") { model.dismiss() }
        }.padding(.horizontal, 20).frame(height: 56)
    }

    var library: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(dim)
                TextField("Search chats or projects", text: $model.query)
                    .textFieldStyle(.plain).focused($searching)
                    .onSubmit { if let first = model.filtered.first { model.select(first) } }
                if !model.query.isEmpty {
                    Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(dim) }
                }
                Divider().frame(height: 15)
                Menu {
                    Button("All apps") { model.source = nil }
                    ForEach(Client.allCases, id: \.self) { item in Button(item.rawValue) { model.source = item } }
                } label: {
                    HStack(spacing: 4) {
                        Text(model.source?.rawValue ?? "All apps")
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    }.font(.system(size: 12, weight: .medium)).foregroundStyle(lilac)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }.padding(.horizontal, 12).frame(height: 36).background(surface, in: RoundedRectangle(cornerRadius: 11)).padding(.horizontal, 18)
            let rows = model.filtered
            if rows.isEmpty {
                Spacer()
                if model.loading { ProgressView().controlSize(.small) }
                else { Text(model.chats.isEmpty ? "No local sessions found" : "No matching chats").foregroundStyle(dim) }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { chat in ChatRow(chat: chat) { model.select(chat) } }
                    }.padding(.horizontal, 10)
                }.padding(.vertical, 8).id(model.query + (model.source?.rawValue ?? ""))
            }
            Divider().padding(.horizontal, 19)
            HStack(spacing: 7) {
                Image(systemName: "tray.and.arrow.down")
                Text("Drop or select a chat to copy")
                Spacer()
                Button { model.receive(DragPayload.read(.general), from: nil) } label: {
                    HStack(spacing: 6) {
                        Text("Paste").foregroundStyle(.white)
                        Text("⌘V").font(.system(size: 11, weight: .medium)).foregroundStyle(dim)
                    }.padding(.horizontal, 9).frame(height: 25).background(surface, in: RoundedRectangle(cornerRadius: 7))
                }.help("Paste a session link or ID")
            }.padding(.horizontal, 20).frame(height: 49).font(.system(size: 12)).foregroundStyle(dim)
        }
    }

}

private struct TransferStatus: View {
    @ObservedObject var model: Model
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let done = model.page == .saved
        ZStack {
            RadialGradient(colors: [done ? Color.mint.opacity(0.14) : lilac.opacity(0.16), .clear],
                           center: .init(x: 0.5, y: 0.18), startRadius: 0, endRadius: 114)
            if done, let receipt = model.receipt {
                VStack(spacing: 13) {
                    if let notice = model.notice {
                        Text(notice).multilineTextAlignment(.center).font(.system(size: 12))
                            .frame(height: 38)
                    } else {
                        HStack(spacing: 9) {
                            CompletionMark()
                            Text("Done").font(.system(size: 17, weight: .semibold))
                        }.frame(height: 38)
                    }
                    Button { model.openSaved() } label: {
                        HStack(spacing: 7) {
                            AppIcon(client: receipt.client, size: 24)
                            Text("Open in " + receipt.client.rawValue).font(.system(size: 14, weight: .semibold))
                            Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(.black).frame(width: 252, height: 40)
                        .background(lilac, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RelayPress())
                    .disabled(model.opening)
                }
                .transition(reduced ? .identity : .offset(y: 5).combined(with: .opacity))
            } else {
                VStack(spacing: 12) {
                    if let destination = model.destination {
                        HStack(spacing: 10) {
                            AppIcon(client: destination.other, size: 42)
                            TransferDots()
                            AppIcon(client: destination, size: 42)
                        }
                        Text("Copying to " + destination.rawValue + "…")
                    } else {
                        TransferDots().frame(height: 42)
                        Text("Finding chat…")
                    }
                }.font(.system(size: 16, weight: .semibold))
                    .transition(reduced ? .identity : .offset(y: -5).combined(with: .opacity))
            }
        }
        .frame(width: 300, height: 126)
        .animation(reduced ? nil : .easeOut(duration: 0.17), value: done)
    }
}

private struct TransferDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var start = Date()
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduced)) { frame in
            let phase = frame.date.timeIntervalSince(start) / 0.55
            Canvas { context, size in
                for i in 0..<6 {
                    let delta = phase - Double(i) * 0.107
                    let amplitude = reduced ? 0.6 : pow((cos(delta * .pi * 2) + 1) / 2, 3)
                    let radius = 1.8 + 1.3 * amplitude
                    let center = CGPoint(x: 5 + Double(i) * 10, y: size.height / 2 - amplitude * 4)
                    let dot = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: dot), with: .color(lilac.opacity(0.3 + amplitude * 0.7)))
                }
            }
        }.frame(width: 60, height: 20).accessibilityHidden(true)
    }
}

private struct CompletionMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var drawn = false
    var body: some View {
        ZStack {
            Circle().fill(Color(red: 0.47, green: 0.94, blue: 0.74))
            Path { path in
                path.move(to: CGPoint(x: 7, y: 13))
                path.addLine(to: CGPoint(x: 11.5, y: 17.5))
                path.addLine(to: CGPoint(x: 20, y: 8.5))
            }
            .trim(from: 0, to: drawn || reduced ? 1 : 0)
            .stroke(.black, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
        }.frame(width: 27, height: 27)
            .onAppear { withAnimation(reduced ? nil : .easeOut(duration: 0.22).delay(0.04)) { drawn = true } }
            .accessibilityHidden(true)
    }
}
