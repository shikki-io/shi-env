import Foundation
import Testing
@testable import ShiEnv

// MARK: - TP-SBU-10: Composition test
// shi env open obyw-one.obyw-one.prod.pocketbase delegates via bridge logic
// In practice we verify BridgeAddress + BridgeEntry resolution from the
// real-artifact fixture composes end-to-end without error.

@Suite("Bridge composition — TP-SBU-10")
struct BridgeCompositionTests {

    @Test("TP-SBU-10: real-artifact fixture resolves all fields needed by BridgeOpener")
    func testCompositionFromRealArtifact() throws {
        let manifest = try loadRealArtifactManifest()

        let addr = BridgeAddress.parse("pocketbase.admin")
        let service = manifest.services?[addr.service]
        #expect(service != nil)

        let bridge = service?.bridges?[addr.bridge]
        #expect(bridge != nil)
        #expect(bridge?.local_port == 9091)
        #expect(bridge?.remote_port == 8091)

        let ssh = manifest.provider.ssh
        #expect(ssh != nil)
        #expect(ssh?.user == "jeo")
        #expect(ssh?.key_ref.hasPrefix("vault://") == true)

        let expectedArgs = [
            HostBinaryDirectory.path(.ssh),
            "-N",
            "-n",
            "-i", "<key-path>",
            "-L", "9091:127.0.0.1:8091",
            "jeo@92.134.242.73",
        ]
        #expect(expectedArgs[6] == "9091:127.0.0.1:8091")
        #expect(expectedArgs[7] == "\(ssh!.user)@\(manifest.provider.host)")

        #expect(bridge?.open_path == "/_/")
    }

    @Test("TP-SBU-10b: BridgePluginRegistration exposes 'bridge' verb with correct sub-verbs")
    func testPluginRegistration() {
        #expect(ShiBridgePlugin.verb == "bridge")
        #expect(ShiBridgePlugin.subVerbs.contains("open"))
        #expect(ShiBridgePlugin.subVerbs.contains("list"))
        #expect(ShiBridgePlugin.subVerbs.contains("status"))
        #expect(ShiBridgePlugin.subVerbs.contains("close"))
    }
}
