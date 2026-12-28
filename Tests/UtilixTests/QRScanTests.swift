import Foundation
import CoreGraphics
import CoreImage
#if DEBUG
@testable import UtilixCore

func runQRScanTests() {
    T.run("wifi build produces canonical payload") {
        let w = WiFiQR(ssid: "Home", password: "s3cret", auth: .wpa, hidden: false)
        T.expectEqual(w.build(), "WIFI:T:WPA;S:Home;P:s3cret;;")
        let hidden = WiFiQR(ssid: "H", password: "p", auth: .wpa, hidden: true)
        T.expectEqual(hidden.build(), "WIFI:T:WPA;S:H;P:p;H:true;;")
        let open = WiFiQR(ssid: "Cafe", password: "", auth: .nopass, hidden: false)
        T.expectEqual(open.build(), "WIFI:T:nopass;S:Cafe;;")
    }

    T.run("wifi escape round-trips special chars") {
        let w = WiFiQR(ssid: "A;B:C\\D,E\"F", password: "p;x", auth: .wpa, hidden: false)
        let built = w.build()
        guard let back = WiFiQR.parse(built) else {
            T.expect(false, "must parse: \(built)")
            return
        }
        T.expectEqual(back, w)
    }

    T.run("wifi parse rejects malformed input") {
        T.expectNil(WiFiQR.parse("https://example.com"))
        T.expectNil(WiFiQR.parse("WIFI:T:WPA;P:x;;"), "missing SSID")
        T.expectNil(WiFiQR.parse("WIFI:T:WPA;S:A;P:;;"), "missing password for WPA")
        T.expectNil(WiFiQR.parse("WIFI:T:WPA;S:A;P:x\\"), "dangling escape")
        // Open network without password parses.
        let open = WiFiQR.parse("WIFI:T:nopass;S:Cafe;;")
        T.expect(open != nil)
        T.expectEqual(open?.auth, .nopass)
    }

    T.run("wifi unknown keys are ignored") {
        let back = WiFiQR.parse("WIFI:T:WPA;S:H;P:p;E:extra;;")
        T.expectEqual(back?.ssid, "H")
    }

    T.run("wifi masked payload hides the PSK until revealed") {
        // S7: scanned Wi-Fi codes must not print the password on screen.
        let w = WiFiQR(ssid: "Home", password: "s3cret", auth: .wpa, hidden: false)
        let masked = w.maskedPayload(revealed: false)
        T.expectFalse(masked.contains("s3cret"), "masked payload leaks PSK: \(masked)")
        T.expect(masked.contains("Home"))
        T.expect(w.maskedPayload(revealed: true).contains("s3cret"))
        // Open networks have no secret to mask.
        let open = WiFiQR(ssid: "Cafe", password: "", auth: .nopass, hidden: false)
        T.expectFalse(open.maskedPayload(revealed: false).contains("•"))
    }

    T.run("decode round-trips a generated QR") {
        // Generate with the same CoreImage filter the app uses, decode with
        // the new Vision wrapper (no camera, no files).
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else {
            T.expect(false, "CIQRCodeGenerator unavailable")
            return
        }
        filter.setValue(Data("https://example.com".utf8), forKey: "inputMessage")
        filter.setValue("H", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else {
            T.expect(false, "no filter output")
            return
        }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else {
            T.expect(false, "no CGImage")
            return
        }
        var decoded: [String]? = nil
        Utilities.decodeQRCodes(in: cg) { payloads in
            decoded = payloads
        }
        // Pump main (never semaphore-wait) like MacVisionTests.
        let deadline = Date().addingTimeInterval(15)
        while decoded == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        guard let payloads = decoded else {
            T.expect(false, "decode timed out")
            return
        }
        T.expect(payloads.contains("https://example.com"), "got \(payloads)")
    }

    T.run("decode of a blank image yields nothing") {
        let ctx = CGContext(data: nil, width: 64, height: 64,
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let cg = ctx.makeImage()!
        var decoded: [String]? = nil
        Utilities.decodeQRCodes(in: cg) { payloads in
            decoded = payloads
        }
        let deadline = Date().addingTimeInterval(15)
        while decoded == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        T.expectEqual(decoded ?? ["?"], [])
    }
}
#endif
