import Foundation

final class LCAddOn {
    static let folderName = "UIAddOns"
    static let builtIns = [LCAddOn(name: "LCSourceManagerAddOn", title: "lc.tabView.sources".loc)]

    let name: String
    let title: String
    let fileURL: URL?

    private init(name: String, title: String? = nil, fileURL: URL? = nil) {
        self.name = name
        self.title = title ?? name
        self.fileURL = fileURL
    }

    var identifier: String { (fileURL == nil ? "builtin." : "external.") + name }
    private var defaultsKey: String { "LCAddOnEnabled." + name }

    var isEnabled: Bool {
        if let fileURL {
            return !fileURL.lastPathComponent.hasSuffix(LCTweakItem.disabledSuffix)
        }
        let defaults = UserDefaults.standard
        return defaults.object(forKey: defaultsKey) == nil || defaults.bool(forKey: defaultsKey)
    }

    func setEnabled(_ enabled: Bool) throws {
        guard let fileURL else {
            UserDefaults.standard.set(enabled, forKey: defaultsKey)
            return
        }
        guard enabled != isEnabled else { return }
        let newName = enabled ? name : name + LCTweakItem.disabledSuffix
        let destination = fileURL.deletingLastPathComponent().appendingPathComponent(newName)
        try FileManager.default.moveItem(at: fileURL, to: destination)
    }

    static func externalAddOns() throws -> [LCAddOn] {
        let fm = FileManager.default
        let root = LCPath.tweakPath.appendingPathComponent(folderName, isDirectory: true)
        for directory in [LCPath.tweakPath, root] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
                return []
            }
        }

        let items = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileResourceTypeKey], options: .skipsHiddenFiles)
        return items.compactMap { url -> LCAddOn? in
            let name = url.lastPathComponent.hasSuffix(LCTweakItem.disabledSuffix)
                ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
            let type = try? url.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType
            guard (name.hasSuffix(".dylib") && type == .regular) ||
                  (name.hasSuffix(".framework") && type == .directory) else { return nil }
            return LCAddOn(name: name, fileURL: url)
        }.sorted { $0.name < $1.name }
    }
}
