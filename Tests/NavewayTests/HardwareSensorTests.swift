import Testing
@testable import Naveway

struct HardwareSensorTests {
    @Test func decodesReadOnlySMCFormatsAndPreservesStoppedFans() {
        #expect(HardwareSensorValue.decode(type: "sp78", bytes: [0x30,0x80]) == 48.5)
        #expect(HardwareSensorValue.decode(type: "fpe2", bytes: [0x17,0x70]) == 1500)
        #expect(HardwareSensorValue.decode(type: "flt ", bytes: [0,0,0x48,0x42]) == 50)
        #expect(HardwareSensorValue.decode(type: "flt ", bytes: [0,0,0xC0,0x7F]) == nil)
        #expect(HardwareSensorValue.decode(type: "sp78", bytes: [0]) == nil)
        let data = HardwareSensorValue.readings(temperatures: ["working":53,"absent":0,"bad":999], fans:[0:0,1:1500,2:-1])
        #expect(data.temperatures == ["working":53] && data.fans == [0:0,1:1500])
    }
}
