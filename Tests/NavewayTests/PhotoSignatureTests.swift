import Testing
@testable import Naveway

struct PhotoSignatureTests {
    @Test func requiresSimilarColorShapeAndAspectRatio() {
        let original = PhotoSignature(difference: 0b10101010, aspect: 1.5, color: [100, 80, 60])
        #expect(original.resembles(PhotoSignature(difference: 0b10101000, aspect: 1.55, color: [99, 75, 75])))
        #expect(!original.resembles(PhotoSignature(difference: 0b01010101, aspect: 1.5, color: [100, 80, 60])))
        #expect(!original.resembles(PhotoSignature(difference: 0b10101010, aspect: 0.8, color: [100, 80, 60])))
        #expect(!original.resembles(PhotoSignature(difference: 0b10101010, aspect: 1.5, color: [25, 80, 60])))
    }
}
