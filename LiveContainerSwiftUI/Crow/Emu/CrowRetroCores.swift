import CrowRetroAPI
import CrowSyncCore
#if canImport(CrowCoreNES)
import CrowCoreNES
#endif
#if canImport(CrowCoreSNES)
import CrowCoreSNES
#endif
#if canImport(CrowCoreN64)
import CrowCoreN64
#endif
#if canImport(CrowCoreDS)
import CrowCoreDS
#endif

/// Optional core packages register here; absent packages leave the system unavailable.
enum CrowRetroRegistry {
    static func core(for id: CrowEmuSystem) -> CrowLibretroCore? {
        var table: UnsafePointer<CrowRetroCore>?
        switch id {
        case .nes:
            #if canImport(CrowCoreNES)
            table = crow_retro_core_nes()
            #endif
            break
        case .snes:
            #if canImport(CrowCoreSNES)
            table = crow_retro_core_snes()
            #endif
            break
        case .n64:
            #if canImport(CrowCoreN64)
            table = crow_retro_core_n64()
            #endif
            break
        case .nds:
            #if canImport(CrowCoreDS)
            table = crow_retro_core_nds()
            #endif
            break
        case .gba, .gb, .gbc: return nil
        }
        guard let table else { return nil }
        return CrowLibretroCore(table: table.pointee)
    }
}
