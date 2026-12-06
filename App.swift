import SwiftUI
import AppKit

private let driveSplitIcon = Bundle.main.url(forResource: "Drive Split", withExtension: "icns").flatMap { NSImage(contentsOf: $0) }

@main struct DriveSplit: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene {
        WindowGroup("Drive Split") { VStack(alignment:.leading,spacing:0) { Panel() }.frame(width:480).padding(24) }
            .windowResizability(.contentSize)
    }
}
class Delegate:NSObject,NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification:Notification) {
        if let icon = driveSplitIcon { NSApp.applicationIconImage = icon }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps:true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool { true }
}
struct Panel:View {
    @State private var source:URL?
    @State private var folder:URL?
    @State private var result:URL?
    @State private var restoring = false
    @State private var busy = false
    @State private var cap:Int64 = 0
    @State private var customMB = "4000"
    @State private var playable = true
    @AppStorage("restoreAfterTransfer") private var autoRestore = true
    @State private var restoreFolder: URL?
    @State private var message = ""
    var movie:Bool { ["mkv","mp4","mov","avi","m4v","ts","webm","mpg","mpeg","mts","m2ts"].contains(source?.pathExtension.lowercased() ?? "") }
    var drive:Volume? { folder.flatMap { try? volume($0) } }
    var requestedLimit:Int64? {
        if cap >= 0 { return cap == 0 ? Int64.max : cap }
        guard let mb=Int64(customMB), mb > 0, mb <= Int64.max/1_000_000 else { return nil }
        return mb*1_000_000
    }
    var needsSplit: Bool {
        guard let source, let drive, let requestedLimit, let n = try? size(source) else { return false }
        return n > min(requestedLimit, drive.limit ?? .max)
    }
    var restoreTarget: URL? {
        if let restoreFolder { return restoreFolder }
        guard let source, let drive, let n = try? size(source), n <= (drive.limit ?? .max) else { return nil }
        return folder
    }
    var plan:String? {
        guard !restoring, let s=source, let v=drive, let n=try? size(s) else { return nil }
        if n > v.free { return "This file needs " + pretty(n) + ". Choose a destination with more space." }
        if !v.known && cap == 0 { return "Choose a maximum part size for this filesystem." }
        guard let requested=requestedLimit else { return "Enter a positive whole number of MB." }
        let limit=min(v.limit ?? Int64.max,requested)
        if n <= limit { return "The " + pretty(n) + " file fits. It will transfer in one piece." }
        let count=1+(n-1)/limit
        let parts=movie && playable && !autoRestore ? "at least " + String(count) + " playable parts (estimate)" : String(count) + " restorable parts"
        return pretty(n) + " → " + parts + ". Maximum " + pretty(limit) + " per part."
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            if let icon = driveSplitIcon {
                HStack(spacing: 9) {
                    Image(nsImage: icon).resizable().frame(width: 40, height: 40).accessibilityHidden(true)
                    Text("Drive Split").font(.title2.weight(.semibold))
                }
            }
            Picker("Action",selection:$restoring) {
                Text("Transfer").tag(false)
                Text("Restore").tag(true)
            }.pickerStyle(.segmented).labelsHidden().onChange(of:restoring) { _ in source=nil; reset() }
            HStack {
                Text(source?.lastPathComponent ?? (restoring ? "Select Restore.drivesplit" : "Select a file")).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Choose File…") { choose(false) }
            }
            HStack {
                Text(folder?.path ?? "Select a drive or folder").lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Destination…") { choose(true) }
            }
            if let v = drive {
                Text(v.name.uppercased() + "  ·  " + pretty(v.free) + " free  ·  " + (v.limit != nil ? "4 GiB single-file ceiling" : v.known ? "Supports large files" : "Limit unknown")).font(.callout).foregroundStyle(.secondary)
            }
            if !restoring {
                Picker("Maximum part size",selection:$cap) {
                    Text("Automatic").tag(Int64(0))
                    ForEach([1,2,4,8,16],id:\.self) { gb in Text("\(gb) GB").tag(Int64(gb)*1_000_000_000) }
                    Text("Custom…").tag(Int64(-1))
                }.onChange(of:cap) { _ in reset() }
                if cap == -1 {
                    HStack { Text("Maximum size in MB"); TextField("MB",text:$customMB).frame(width:90) }
                }
                Toggle("Restore after transfer", isOn: $autoRestore).onChange(of:autoRestore) { _ in reset() }
                if autoRestore && needsSplit {
                    HStack {
                        Text(restoreTarget?.path ?? "Choose a drive that fits the full file").lineLimit(2).truncationMode(.middle)
                        Spacer()
                        Button("Restore To…") { chooseRestoreFolder() }
                    }
                }
                if movie && !autoRestore {
                    Toggle("Make oversized movies into playable MKV parts",isOn:$playable).onChange(of:playable) { _ in reset() }
                }
                Text(autoRestore ? "Split files are reassembled automatically. Choose a different restore folder to keep the transferred parts as well." : movie && playable ? "Playable parts keep the original audio and video quality. Chapter markers are omitted." : "Oversized files become numbered parts. Keep the parts and restore file together.").font(.callout).foregroundStyle(.secondary)
            }
            if let plan { Text(plan).font(.headline).fixedSize(horizontal:false,vertical:true) }
            Divider()
            HStack {
                if let result { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result]) } }
                Spacer()
                Button(restoring ? "Restore File" : autoRestore && needsSplit ? "Transfer and Restore" : "Transfer File") { start() }
                    .keyboardShortcut(.defaultAction).disabled(source == nil || folder == nil || (!restoring && (requestedLimit == nil || (autoRestore && needsSplit && restoreTarget == nil) || (drive?.known == false && cap == 0))))
            }
        }.disabled(busy)
        if !message.isEmpty {
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Text(message).font(.callout).textSelection(.enabled)
                Spacer()
            }.padding(.top,12)
        }
    }
    func reset() { result=nil; message="" }
    func chooseRestoreFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reset()
        restoreFolder = url
    }
    func choose(_ directory:Bool) {
        let p = NSOpenPanel()
        p.canChooseDirectories=directory
        p.canChooseFiles = !directory
        p.canCreateDirectories=directory
        if directory && folder == nil { p.directoryURL=URL(fileURLWithPath:"/Volumes") }
        guard p.runModal() == .OK, let url=p.url else { return }
        reset()
        restoreFolder=nil
        if directory { folder=url } else { source=url }
    }
    func start() {
        guard let s=source, let d=folder else { return }
        busy=true
        result=nil
        message="Preparing…"
        let restoreMode=restoring, limit=(cap == 0 ? nil : requestedLimit), media=movie && playable
        let target = autoRestore && needsSplit ? restoreTarget : nil
        DispatchQueue.global(qos:.userInitiated).async {
            var last = Date.distantPast
            let report:Report = { text in
                if Date().timeIntervalSince(last) > 0.25 {
                    last=Date()
                    DispatchQueue.main.async { message=text }
                }
            }
            do {
                let saved: URL
                if restoreMode {
                    saved = try restore(s,d,report)
                } else if let target {
                    saved = try transferAndRestore(s, to:d, limit:limit, restoreTo:target, report:report)
                } else {
                    saved = try transfer(s,d,limit,media,report)
                }
                DispatchQueue.main.async { result=saved; busy=false; message="Complete. Saved " + saved.path }
            } catch {
                DispatchQueue.main.async { busy=false; message=error.localizedDescription }
            }
        }
    }
}
