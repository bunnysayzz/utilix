import Foundation
#if DEBUG
@testable import UtilixCore

// GIF budget + take-editor math. No SCKit/AVFoundation in tests (can't run
// headless); the session lifecycle is build + manual verified.
func runGifBudgetTests() {

    T.run("sample times respect fps and the frame ceiling") {
        T.expectEqual(GIFBudget.sampleTimes(duration: 0.0), [])
        T.expectEqual(GIFBudget.sampleTimes(duration: 0.1), [0.0])
        let one = GIFBudget.sampleTimes(duration: 1.0)
        T.expectEqual(one.count, 10)
        T.expectEqual(one.first, 0.0)
        // Default behavior is unchanged: 15s at 10fps is the same 150 frames
        // the old 150-frame guardrail produced.
        T.expectEqual(GIFBudget.sampleTimes(duration: 15.0).count, 150)
        // The 30s option rides the 300-frame ceiling.
        T.expectEqual(GIFBudget.sampleTimes(duration: 30.0).count, 300)
        // A longer take or a faster rate clamps rather than growing.
        T.expectEqual(GIFBudget.sampleTimes(duration: 60.0).count, GIFBudget.maxFrameCeiling)
        T.expectEqual(GIFBudget.sampleTimes(duration: 30.0, fps: 12).count, GIFBudget.maxFrameCeiling)
    }

    T.run("frame spacing is exactly 1/fps at every offered rate") {
        for fps in GIFBudget.exportFPSOptions {
            let times = GIFBudget.sampleTimes(duration: 2.0, fps: fps)
            T.expectEqual(times.count, Int(2.0 * fps))
            for i in 1..<times.count {
                let gap = times[i] - times[i - 1]
                T.expect(abs(gap - 1.0 / fps) < 1e-9, "gap \(gap) at \(fps)fps")
            }
        }
    }

    T.run("budget constants match the documented guardrails") {
        T.expectEqual(GIFBudget.captureFPS, 12.0)
        T.expectEqual(GIFBudget.defaultExportFPS, 10.0)
        T.expectEqual(GIFBudget.defaultMaxWidth, 640)
        T.expectEqual(GIFBudget.defaultMaxSeconds, 15.0)
        T.expectEqual(GIFBudget.maxFrameCeiling, 300)
        T.expectEqual(GIFBudget.widthOptions, [480, 640, 960])
        T.expectEqual(GIFBudget.lengthOptions, [15, 30])
        // Export fps never exceeds capture: sampling above it would duplicate
        // frames and lie about smoothness.
        T.expect(GIFBudget.exportFPSOptions.allSatisfy { $0 <= GIFBudget.captureFPS })
    }

    T.run("speed edit halves at 2x, doubles at 0.5x, and clamps") {
        let times = (0..<100).map { Double($0) / 10 }
        T.expectEqual(GifEditEngine.speedSampleTimes(times, speed: 1.0)?.count, 100)
        T.expectEqual(GifEditEngine.speedSampleTimes(times, speed: 2.0)?.count, 50)
        T.expectEqual(GifEditEngine.speedSampleTimes(times, speed: 0.5)?.count, 200)
        // The ceiling wins over the repeat count.
        T.expectEqual(GifEditEngine.speedSampleTimes(times, speed: 0.5, maxFrames: 120)?.count, 120)
        T.expectNil(GifEditEngine.speedSampleTimes([], speed: 2.0))
        T.expectNil(GifEditEngine.speedSampleTimes(times, speed: 0))
    }

    T.run("crop rects validate, clamp and map to pixels") {
        let drag = GifEditEngine.cropRect(from: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4))
        T.expectEqual(drag, GifEditEngine.CropRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4))
        // Slivers refuse rather than exporting a stripe.
        T.expectNil(GifEditEngine.cropRect(from: CGRect(x: 0, y: 0, width: 0.05, height: 0.8)))
        // Poking out of the take shifts back inside instead of squashing.
        let shifted = GifEditEngine.cropRect(from: CGRect(x: 0.9, y: 0.9, width: 0.4, height: 0.4))
        T.expectEqual(shifted?.x, 0.6)
        T.expectEqual(shifted?.y, 0.6)
        T.expectEqual(shifted?.width, 0.4)
        // Top-left origin maps straight to CGImage.cropping coordinates.
        let pixels = GifEditEngine.CropRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4)
            .pixelRect(in: CGSize(width: 1000, height: 500))
        T.expectEqual(pixels, CGRect(x: 100, y: 100, width: 500, height: 200))
        T.expectNil(drag?.pixelRect(in: CGSize(width: 0, height: 0)))
    }

    T.run("trim honours a custom ceiling and refuses nonsense") {
        let trimmed = GifEditEngine.trimSampleTimes(duration: 10, fps: 10, in: 2, out: 5, maxFrames: 20)
        T.expectEqual(trimmed?.count, 20)
        T.expectNil(GifEditEngine.trimSampleTimes(duration: 10, fps: 10, in: 5, out: 5))
    }

    T.run("recorder settings round-trip through defaults and clamp") {
        let beforeFPS = UserDefaults.standard.object(forKey: "utilix_gif_fps") as? Double
        let beforeSeconds = UserDefaults.standard.object(forKey: "utilix_gif_max_seconds") as? Double
        let r = ScreenRecorder()
        r.gifFPS = 12
        r.maxLengthSeconds = 30
        let r2 = ScreenRecorder()
        T.expectEqual(r2.gifFPS, 12)
        T.expectEqual(r2.maxLengthSeconds, 30)
        // Restore: tests must not flip user prefs.
        if let beforeFPS {
            r.gifFPS = beforeFPS
        } else {
            UserDefaults.standard.removeObject(forKey: "utilix_gif_fps")
        }
        if let beforeSeconds {
            r.maxLengthSeconds = beforeSeconds
        } else {
            UserDefaults.standard.removeObject(forKey: "utilix_gif_max_seconds")
        }
    }

    T.run("a stale stored fps or length is clamped on load") {
        let beforeFPS = UserDefaults.standard.object(forKey: "utilix_gif_fps") as? Double
        let beforeSeconds = UserDefaults.standard.object(forKey: "utilix_gif_max_seconds") as? Double
        UserDefaults.standard.set(7.0, forKey: "utilix_gif_fps")
        UserDefaults.standard.set(45.0, forKey: "utilix_gif_max_seconds")
        let r = ScreenRecorder()
        T.expectEqual(r.gifFPS, GIFBudget.defaultExportFPS)
        T.expectEqual(r.maxLengthSeconds, GIFBudget.defaultMaxSeconds)
        if let beforeFPS {
            UserDefaults.standard.set(beforeFPS, forKey: "utilix_gif_fps")
        } else {
            UserDefaults.standard.removeObject(forKey: "utilix_gif_fps")
        }
        if let beforeSeconds {
            UserDefaults.standard.set(beforeSeconds, forKey: "utilix_gif_max_seconds")
        } else {
            UserDefaults.standard.removeObject(forKey: "utilix_gif_max_seconds")
        }
    }

    T.run("recorder progress and elapsed text stay bounded") {
        // progress/elapsedText are pure formatting over `elapsed`; verify
        // the math contract without touching SCKit (headless-safe).
        let r = ScreenRecorder()
        T.expectEqual(r.progress, 0)
        T.expectEqual(r.elapsedText, "0:00")
        T.expectFalse(r.isRecording)
        T.expectNil(r.lastGIFURL)
        T.expectNil(r.lastMP4URL)
        T.expectNil(r.error)
    }

    T.run("recorder keepMP4 round-trips through defaults") {
        let before = UserDefaults.standard.object(forKey: "utilix_gif_keep_mp4") as? Bool ?? false
        let r = ScreenRecorder()
        r.keepMP4 = !before
        T.expectEqual(UserDefaults.standard.object(forKey: "utilix_gif_keep_mp4") as? Bool, !before)
        let r2 = ScreenRecorder()
        T.expectEqual(r2.keepMP4, !before)
        r.keepMP4 = before // restore: tests must not flip user prefs
        T.expectEqual(ScreenRecorder().keepMP4, before)
    }
}
#endif
