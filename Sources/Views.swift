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
        for client in Client.supported {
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
                Image(systemName: client == .external ? "doc.text.fill" : "terminal.fill").resizable().scaledToFit()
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
        }.onHover { over = $0 }.help("Choose a destination for \(chat.title)")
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
            } else if model.page == .choosing {
                DestinationPicker(model:model)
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
                        Text("Relay " + (Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "")).font(.headline)
                        Text("Drag from Codex, Claude, T3 Code or Conductor. You can also paste a local chat link or transcript.")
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
                        Text("Reads the dragged row and its project or workspace to tell duplicate titles apart.")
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
                    ForEach(Client.supported, id: \.self) { item in Button(item.displayName) { model.source = item } }
                } label: {
                    HStack(spacing: 4) {
                        Text(model.source?.displayName ?? "All apps")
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
                        ForEach(rows, id: \.key) { chat in ChatRow(chat: chat) { model.select(chat) } }
                    }.padding(.horizontal, 10)
                }.padding(.vertical, 8).id(model.query + (model.source?.displayName ?? ""))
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

private struct DestinationIcon: View {
    let target: Destination
    let size: CGFloat
    var body: some View {
        Group {
            switch target {
            case .session(let client): AppIcon(client:client,size:size)
            case .editor(let url), .paste(let url): Image(nsImage:NSWorkspace.shared.icon(forFile:url.path)).resizable().interpolation(.high)
            case .markdown, .clipboard:
                Image(systemName:target == .clipboard ? "doc.on.clipboard" : "doc.text")
                    .font(.system(size:size*0.62,weight:.medium))
            }
        }.frame(width:size,height:size)
    }
}

private struct DestinationCard: View {
    let target: Destination
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var pointer: CGPoint?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let x = reduced ? 0 : pointer?.x ?? 0
        let y = reduced ? 0 : pointer?.y ?? 0
        let glow = UnitPoint(x: 0.5 + 0.42 * x, y: 0.5 + 0.42 * y)
        GeometryReader { bounds in
            Button(action: action) {
                VStack(spacing: 4) {
                    DestinationIcon(target: target, size: 52)
                        .accessibilityHidden(true)
                    Text(target.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.86)
                }
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.white.opacity(0.046), in: shape)
                .background(
                    RadialGradient(colors: [lilac.opacity(0.10), .clear], center: glow,
                                   startRadius: 0, endRadius: 76)
                        .opacity(pointer == nil ? 0 : 1).clipShape(shape))
                .overlay(shape.strokeBorder(lilac.opacity(pointer == nil ? 0.055 : 0.15), lineWidth: 0.8))
                .rotation3DEffect(.degrees(-6.4 * y), axis: (1, 0, 0), perspective: bounds.size.height / 310)
                .rotation3DEffect(.degrees(7.6 * x), axis: (0, 1, 0), perspective: bounds.size.width / 310)
                .animation(reduced ? nil : .easeOut(duration: pointer == nil ? 0.16 : 0.11), value: pointer)
                .contentShape(Rectangle())
            }
            .buttonStyle(RelayPress())
            .accessibilityLabel("Copy to " + target.name)
            // Keep the tracking surface flat so the tilted edges never move under the pointer.
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    pointer = reduced ? .zero : CGPoint(
                        x: 2 * point.x / max(1, bounds.size.width) - 1,
                        y: 2 * point.y / max(1, bounds.size.height) - 1)
                case .ended:
                    pointer = nil
                }
            }
        }
        .frame(height: 86)
    }
}

private struct DestinationPicker: View {
    @ObservedObject var model: Model
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                CircleButton(name:"chevron.left",help:"Back to chats") {
                    if model.workspaces != nil {
                        model.workspaces = nil
                        model.notice = nil
                        model.layoutChanged()
                        return
                    }
                    model.reset()
                    model.source = nil
                    model.refresh()
                }
                Spacer()
                Text(model.workspaces == nil ? "Copy to" : "Conductor workspace")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                CircleButton(name:"xmark",help:"Close") { model.dismiss() }
            }.padding(.horizontal,16).frame(height:49)
            if let notice = model.notice {
                VStack(alignment:.leading,spacing:5) {
                    Text(notice).lineLimit(3).fixedSize(horizontal:false,vertical:true)
                    if model.needsFolder { Button("Choose another folder…",action:model.chooseFolder).foregroundStyle(lilac) }
                }.font(.system(size:12)).foregroundStyle(.orange).frame(maxWidth:.infinity,alignment:.leading)
                    .padding(.horizontal,22).padding(.bottom,8)
            }
            if let workspaces = model.workspaces {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(workspaces) { workspace in
                            Button { model.copy(to:.session(.conductor),folder:workspace.path) } label: {
                                HStack {
                                    Image(systemName:"folder")
                                    Text(workspace.path).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Image(systemName:"chevron.right")
                                }.padding(.horizontal,12).frame(height:44).contentShape(Rectangle())
                            }
                        }
                        Button("Refresh workspaces") { model.copy(to:.session(.conductor)) }
                            .foregroundStyle(lilac).frame(height:38)
                        Button("Open Conductor ↗") { Desktop.openConductor { _ in } }
                            .foregroundStyle(lilac).frame(height:38)
                    }.padding(.horizontal, 10).padding(.vertical, 5)
                }
            } else if !model.choices.isEmpty {
                HStack(spacing: 6) {
                    ForEach(model.choices) { target in
                        DestinationCard(target: target) { model.copy(to: target) }
                    }
                }
                .padding(.horizontal, 13)
            }
        }
        .frame(width: model.pickerWidth, height: model.panelHeight, alignment: .top)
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
                            Text(receipt.client == .conductor ? "Saved in " + (receipt.cwd as NSString).lastPathComponent : "Done").lineLimit(1).truncationMode(.middle).font(.system(size: 17, weight: .semibold))
                        }.frame(height: 38)
                    }
                    Button { model.openSaved() } label: {
                        HStack(spacing: 7) {
                            DestinationIcon(target:receipt.destination,size:22)
                            Text(receipt.action).lineLimit(1).minimumScaleFactor(0.75).font(.system(size: 14, weight: .semibold))
                            if receipt.destination != .clipboard { Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold)) }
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
                            AppIcon(client:model.active?.source ?? .external,size:42)
                            TransferDots()
                            DestinationIcon(target:destination,size:42)
                        }
                        Text("Copying to " + destination.name + "…").lineLimit(1).minimumScaleFactor(0.72)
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
