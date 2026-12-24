import Foundation
import MainDomain
import MainStore

// Local-only provisioning and recovery. No administration command is part of DeviceRequest.
enum LabServer {
    static func run(_ args: [String]) throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        try ProtectedFiles.prepare(root)
        let host = root.appendingPathComponent("host")
        let hostKey = host.appendingPathComponent("store.secret")
        let recoveryFile = root.appendingPathComponent("recovery/archive.secret")
        let backups = root.appendingPathComponent("backups")

        if args == ["--lab-init"] {
            let service = ProfileKeys().service
            try LabFiles.create(service, at: hostKey)
            try LabFiles.create(ProfileKeys(owner: service.owner).service, at: recoveryFile)
        }
        let recovery = try LabFiles.read(ServiceKey.self, at: recoveryFile)
        let restore = args.count == 2 && args[0] == "--lab-restore" && args[1].hasPrefix("/")
        if restore { try LabFiles.create(ProfileKeys(owner: recovery.owner).service, at: hostKey) }
        let access = try Bootstrap(key: LabFiles.read(ServiceKey.self, at: hostKey))
        guard restore || args == ["--lab-init"] || FileManager.default.fileExists(
            atPath: host.appendingPathComponent("main.sqlite").path) else { throw DomainError.storage }
        // The drill can lose its SQLite directory, never the independent deletion
        // witness. Use it in place. Copying an old journal into the drill is unsafe.
        let reference = host.appendingPathComponent("authority.sealed")
        let authority: URL
        if restore {
            authority = URL(fileURLWithPath: args[1], isDirectory: true).resolvingSymlinksInPath()
            try ProtectedFiles.prepare(authority)
            try LabFiles.create(access.key.cipher.seal(authority.path, context: "authority.v1"), at: reference)
        } else if FileManager.default.fileExists(atPath: reference.path) {
            let bytes = try LabFiles.read(Data.self, at: reference)
            let path = try access.key.cipher.open(String.self, bytes, context: "authority.v1")
            authority = URL(fileURLWithPath: path, isDirectory: true)
        } else { authority = root }
        let db = try Repository(directory: host, access: access, recoveryKey: recovery,
                                backupDirectory: backups, authorityRoot: authority)
        if restore {
            let response = db.handle(Request(.restore, access: access))
            guard let state = response.snapshot, let epoch = response.epoch else { throw DomainError.damaged }
            let check = db.handle(Request(.changes(since: 0), access: access))
            guard check.epoch == epoch, check.snapshot?.cursor == state.cursor,
                  Set(check.snapshot?.records.map(\.id) ?? []) == Set(state.records.map(\.id))
            else { throw DomainError.damaged }
            print("restore · cursor=\(state.cursor) · records=\(state.records.count)")
        }

        if restore || args == ["--lab-init"] {
            for name in ["A", "B"] {
                let identity = DeviceIdentity(owner: access.key.owner)
                let grant = try identity.registration(grants: Grants(), maintenance: name == "A",
                                                      expires: Date().addingTimeInterval(7 * 86400))
                try LabFiles.create(identity, at: root.appendingPathComponent("devices/\(name)/device.secret"))
                try LabFiles.create(grant.id, at: host.appendingPathComponent(name + ".registration"))
                try db.enroll(grant)
            }
        } else if args.count == 2 && args[0] == "--lab-revoke" && ["A", "B"].contains(args[1]) {
            try db.revoke(LabFiles.read(UUID.self, at: host.appendingPathComponent(args[1] + ".registration")))
        } else if args.count == 2 && args[0] == "--lab-rotate" && ["A", "B"].contains(args[1]) {
            let name = args[1]
            let previous = host.appendingPathComponent(name + ".registration")
            let id = try LabFiles.read(UUID.self, at: previous)
            let identity = DeviceIdentity(owner: access.key.owner)
            let fresh = try identity.registration(grants: Grants(), maintenance: name == "A",
                                                  expires: Date().addingTimeInterval(7 * 86400))
            let device = root.appendingPathComponent("devices/" + name)
            let staged = root.appendingPathComponent("devices/new-" + fresh.id.uuidString)
            let retired = root.appendingPathComponent("devices/retired-" + id.uuidString)
            try LabFiles.create(identity, at: staged.appendingPathComponent("device.secret"))
            try FileManager.default.copyItem(at: host.appendingPathComponent("server.der"),
                                             to: staged.appendingPathComponent("server.der"))
            try db.replace(id, with: fresh)
            if FileManager.default.fileExists(atPath: device.path) {
                try FileManager.default.moveItem(at: device, to: retired)
            }
            try FileManager.default.moveItem(at: staged, to: device)
            try ProtectedFiles.write(Codec.encode(fresh.id), to: previous)
        } else if args == ["--lab-backup"] {
            guard db.handle(Request(.backup, access: access)).committed == true,
                  db.handle(Request(.previewBackup, access: access)).snapshot != nil else { throw DomainError.storage }
        } else if args == ["--gateway"] {
            let input = FileHandle.standardInput
            while true {
                let response: Response
                do {
                    let request = try Packet.receive(DeviceRequest.self, from: input)
                    response = db.handleDevice(request)
                } catch DomainError.damaged { response = Response(issue: .invalid) }
                catch DomainError.unavailable { return }
                try Packet.send(response, to: .standardOutput)
            }
        } else { throw DomainError.invalid }
    }
}
