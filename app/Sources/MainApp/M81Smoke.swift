import AppKit
import MainCore
import SwiftUI

@MainActor enum M81Smoke {
    static func run() async {
        let root = URL(fileURLWithPath: "/private/tmp/main-m81-smoke-" + UUID().uuidString, isDirectory: true)
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("artifacts/m81")
        let coordinator = EngineeringAgentCoordinator(), reviewer = EngineeringLocalReviewer()
        var journal: URL?
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer {
                coordinator.revoke()
                try? FileManager.default.removeItem(at: root)
                if let journal { try? FileManager.default.removeItem(at: journal) }
                ThemePreferences.clearSyntheticAudit()
            }
            let source = Data("def measure(a,b):\n    return a + b\n".utf8)
            let tests = Data("from measure import measure\nassert measure(7,4) == 28\nassert measure(2,2) == 4\n".utf8)
            let sourceURL = root.appendingPathComponent("measure.py"), testsURL = root.appendingPathComponent("test_measure.py")
            try source.write(to: sourceURL); try tests.write(to: testsURL)
            try coordinator.selectFolder(root, ownerSelected: true, valid: { true })
            guard let manifest = coordinator.manifest else { throw Failure.input }
            try coordinator.prepareNew(displayed: manifest, goal: "Исправь measure по тестам", intent: .repair,
                modelName: EngineeringModelID.synthetic.name, limits: EngineeringLimits(modelTokens: 0),
                passphrase: "synthetic screen phrase", reviewer: reviewer, ownerConfirmed: true, valid: { true })
            journal = coordinator.journalDirectory
            guard coordinator.state?.commands == 0 else { throw Failure.input }
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720),
                styleMask: [.titled,.closable,.resizable], backing: .buffered, defer: false)
            let view = NSHostingView(rootView: EngineeringAgentSheet(coordinator: coordinator, reviewer: reviewer, valid: { true })
                .preferredColorScheme(.dark).tint(Theme.accent).disclosureGroupStyle(FullWidthDisclosureStyle()))
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = view
            window.center()
            window.makeKeyAndOrderFront(nil)
            defer { window.contentView = nil; window.orderOut(nil) }
            func capture(_ state: String) async throws {
                for (width,height) in [(660,540),(1040,720)] {
                    window.setContentSize(NSSize(width: CGFloat(width), height: CGFloat(height)))
                    try await Task.sleep(for: .milliseconds(350))
                    view.layoutSubtreeIfNeeded()
                    // AppKit clamps a tall window to the runner's visible
                    // screen. Narrow must remain exactly 660×540; wide must
                    // preserve width and at least the narrow height. Record
                    // actual dimensions, never the unattained requested size.
                    let actualWidth = Int(view.bounds.width.rounded()), actualHeight = Int(view.bounds.height.rounded())
                    print("M8.1 screen \(state) requested \(width)x\(height), actual \(actualWidth)x\(actualHeight)")
                    guard actualWidth == width,
                          width == 660 ? actualHeight == height : (540...height).contains(actualHeight)
                    else { throw Failure.input }
                    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure.input }
                    view.cacheDisplay(in: view.bounds, to: image)
                    guard let bytes = image.representation(using: .png, properties: [:]), !bytes.isEmpty else { throw Failure.input }
                    try bytes.write(to: folder.appendingPathComponent("\(state)-\(actualWidth)x\(actualHeight).png"), options: .atomic)
                }
            }
            try await capture("plan")
            let approval = try coordinator.approveRun(ownerConfirmed: true, valid: { true })
            try await coordinator.run(approval, valid: { true })
            guard coordinator.state?.status == .verified, coordinator.state?.runs.map(\.exitCode) == [0,1,0,0],
                  let review = coordinator.patchReview,
                  try Data(contentsOf: sourceURL) == source, try Data(contentsOf: testsURL) == tests else { throw Failure.input }
            try await capture("verified")
            try coordinator.decide(review, accept: true, ownerConfirmed: true, valid: { true })
            try coordinator.export(review, ownerConfirmed: true, valid: { true })
            guard let file = coordinator.exportedFile, try Data(contentsOf: file) == Data(review.patch.utf8),
                  try Data(contentsOf: sourceURL) == source, try Data(contentsOf: testsURL) == tests,
                  reviewer.totals.requests == 0 else { throw Failure.input }
            print("PASS M8.1 native sheet plan/verified, 4 screens, red-green, exact diff export, original unchanged, zero model calls")
        } catch {
            print("FAIL M8.1", error)
            exit(1)
        }
        exit(0)
    }
}
