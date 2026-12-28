import Foundation
#if DEBUG
@testable import UtilixCore

func runSmartDetectTests() {
    T.run("empty input yields nothing") {
        T.expect(SmartDetectRouter.detect("").isEmpty)
        T.expect(SmartDetectRouter.detect("   ").isEmpty)
    }

    T.run("hex color detected, prose is not a color") {
        let hits = SmartDetectRouter.detect("#ff5733")
        T.expect(hits.contains { $0.toolID == "colorPicker" })
        let prose = SmartDetectRouter.detect("hello world this is prose")
        T.expectFalse(prose.contains { $0.toolID == "colorPicker" })
    }

    T.run("URL suggests QR") {
        let hits = SmartDetectRouter.detect("https://example.com/menu")
        T.expect(hits.contains { $0.toolID == "qrURL" })
    }

    T.run("email suggests QR email") {
        let hits = SmartDetectRouter.detect("user@example.com")
        T.expect(hits.contains { $0.toolID == "qrEmail" })
    }

    T.run("JSON object suggests formatter") {
        let hits = SmartDetectRouter.detect("{\"name\":\"ada\",\"n\":3}")
        T.expect(hits.contains { $0.toolID == "json_format" })
    }

    T.run("JWT suggests decoder, not base64") {
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJVadQssw5c"
        let hits = SmartDetectRouter.detect(jwt)
        T.expect(hits.first?.toolID == "jwt_decode")
    }

    T.run("UUID detected") {
        let hits = SmartDetectRouter.detect("550e8400-e29b-41d4-a716-446655440000")
        T.expect(hits.contains { $0.toolID == "uuid" })
    }

    T.run("unix timestamp detected, short number is not") {
        let hits = SmartDetectRouter.detect("1611241901")
        T.expect(hits.contains { $0.toolID == "timestamp" })
        let small = SmartDetectRouter.detect("42")
        T.expectFalse(small.contains { $0.toolID == "timestamp" })
    }

    T.run("0x hex suggests base convert") {
        let hits = SmartDetectRouter.detect("0xff")
        T.expect(hits.contains { $0.toolID == "baseConvert" })
    }

    T.run("prose yields no strong suggestion") {
        let hits = SmartDetectRouter.detect("buy milk tomorrow morning")
        // At most weak/no hits; never a confident misroute.
        T.expect(hits.allSatisfy { $0.confidence < 0.8 })
    }

    T.run("ranking is deterministic") {
        let a = SmartDetectRouter.detect("{\"a\":1}").map(\.toolID)
        let b = SmartDetectRouter.detect("{\"a\":1}").map(\.toolID)
        T.expectEqual(a, b)
    }
}
#endif
