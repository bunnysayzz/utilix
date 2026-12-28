import Foundation
#if DEBUG
@testable import UtilixCore

// Audit FC1 regression.
//
// The compressor's queue drained on BOTH the completion callback and the
// boolean return from compressFile, but every early refusal signals both, so
// one bad file made the drain pop two files and run two ImageIO conversions at
// once (clearing the busy flag and mis-counting the batch mid-flight).
//
// The fix is one signal: the completion. That only holds if compressFile calls
// the completion exactly once on EVERY path, which is what this pins.

func runCompressContractTests() {
    let utilities = Utilities()

    T.run("an unsupported file refuses and still completes exactly once") {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("utilix-contract-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        guard (try? "not an image or a pdf".write(to: url, atomically: true, encoding: .utf8)) != nil else {
            T.expect(false, "could not stage the fixture file")
            return
        }
        var completions = 0
        let started = utilities.compressFile(url, quality: 80, format: .jpeg) { _ in
            completions += 1
        }
        T.expectFalse(started, "an unsupported file refuses instead of starting work")
        T.expectEqual(completions, 1, "exactly one completion, so the queue drains once")
    }

    T.run("a missing file refuses and completes exactly once") {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("utilix-missing-\(UUID().uuidString).png")
        var completions = 0
        let started = utilities.compressFile(url, quality: 80, format: .jpeg) { _ in
            completions += 1
        }
        T.expectFalse(started)
        T.expectEqual(completions, 1, "the refusal path still reports back")
    }

    // MARK: One batch engine (audit FC5)

    T.run("a batch is refused while another is in flight, and names its failures") {
        // The Finder service and the pane used to run their own engines: the
        // service fired up to five converts at once and reported only a tally.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("utilix-batch-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let unsupported = dir.appendingPathComponent("notes.txt")
        _ = try? "not an image or a pdf".write(to: unsupported, atomically: true, encoding: .utf8)

        let settings = CompressionSettings(quality: 80, format: .jpeg,
                                           maxLongEdge: nil, stripEXIF: true)
        var outcome: CompressionBatchOutcome?
        let started = utilities.runCompressionBatch([unsupported], settings: settings) { result in
            outcome = result
        }
        T.expect(started, "the first batch starts")
        // The flag is set before any work is dispatched, so a second entry
        // point is refused immediately rather than racing the history cap.
        let refused = utilities.runCompressionBatch([unsupported], settings: settings) { _ in }
        T.expectFalse(refused, "one compression batch app-wide")

        // The runner reports on main, so drain the run loop rather than
        // blocking the thread it reports on.
        let deadline = Date().addingTimeInterval(10)
        while outcome == nil, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        T.expectEqual(outcome?.attempted, 1)
        T.expectEqual(outcome?.completed, 0)
        T.expectEqual(outcome?.errors.count, 1, "the reason travels with the file")
        T.expect(outcome?.errors.first?.contains("notes.txt") == true,
                 "the failure names the file it came from")
        T.expectFalse(utilities.isCompressionBatchRunning, "the flag is cleared at the end")
    }

    T.run("the saved compression settings are read through one reader") {
        let name = "utilix.tests.compressSettings"
        UserDefaults.standard.removePersistentDomain(forName: name)
        guard let store = UserDefaults(suiteName: name) else {
            T.expect(false, "could not make a scratch defaults suite")
            return
        }
        defer { UserDefaults.standard.removePersistentDomain(forName: name) }

        let fresh = CompressionSettings.saved(defaults: store)
        T.expectEqual(fresh.quality, 80)
        T.expectEqual(fresh.format, .jpeg)
        T.expectNil(fresh.maxLongEdge)
        T.expect(fresh.stripEXIF)

        store.set(45.0, forKey: "utilix_compress_quality")
        store.set("png", forKey: "utilix_compress_format")
        store.set(2048, forKey: "utilix_compress_edge")
        store.set(false, forKey: "utilix_compress_stripexif")
        let tuned = CompressionSettings.saved(defaults: store)
        T.expectEqual(tuned.quality, 45)
        T.expectEqual(tuned.format, .png)
        T.expectEqual(tuned.maxLongEdge, 2048)
        T.expectFalse(tuned.stripEXIF)
    }

    // MARK: Batch save plan (audit FC4)

    T.run("a batch save never overwrites the folder or its own earlier rows") {
        // The folder already holds one of the names, and the batch itself has a
        // duplicate pair: all three must come out distinct.
        let names = CompressorEngine.batchSaveNames(
            ["photo_utilix.jpg", "photo_utilix.jpg", "holiday_utilix.png"],
            taken: ["photo_utilix.jpg"])
        T.expectEqual(names.count, 3)
        T.expectEqual(Set(names).count, 3, "every destination is distinct")
        T.expectEqual(names[0], "photo_utilix 2.jpg")
        T.expectEqual(names[1], "photo_utilix 3.jpg")
        T.expectEqual(names[2], "holiday_utilix.png")
    }

    T.run("a batch save into an empty folder keeps the suggested names verbatim") {
        T.expectEqual(CompressorEngine.batchSaveNames(["a_utilix.jpg", "b_utilix.webp"], taken: []),
                      ["a_utilix.jpg", "b_utilix.webp"])
        // No rows is not a crash and not a phantom file.
        T.expectEqual(CompressorEngine.batchSaveNames([], taken: ["x"]).count, 0)
    }

    T.run("the suggested name carries the ACTUAL output extension") {
        // png→jpg conversion: the stored output is a .jpg, so the suggested
        // name must not say .png (the P0 this rule exists for).
        let converted = CompressedFile(title: "p", originalFileName: "shot.png",
                                       originalFileSize: 100, compressedFileSize: 40,
                                       quality: 80, fileType: .image,
                                       filePath: "/tmp/shot_utilix.jpg")
        T.expectEqual(converted.outputExtension, "jpg")
        T.expectEqual(converted.suggestedSaveName, "shot_utilix.jpg")
        // A stored output with no extension falls back to the source's, and a
        // nameless pair degrades to a bare stem rather than a trailing dot.
        let bare = CompressedFile(title: "b", originalFileName: "noext",
                                  originalFileSize: 1, compressedFileSize: 1,
                                  quality: 80, fileType: .image,
                                  filePath: "/tmp/noext")
        T.expectEqual(bare.outputExtension, "")
        T.expectEqual(bare.suggestedSaveName, "noext_utilix")
    }

    // MARK: Batch status wording (audit FC3, BR4)

    T.run("the primary names its own progress and offers the stop") {
        T.expectEqual(BatchStatus.primaryTitle(isBusy: false, done: 0, total: 0, queued: 0, verb: .compress),
                      "Choose Files")
        T.expectEqual(BatchStatus.primaryTitle(isBusy: false, done: 0, total: 0, queued: 3, verb: .compress),
                      "Compress 3 Files")
        T.expectEqual(BatchStatus.primaryTitle(isBusy: false, done: 0, total: 0, queued: 1, verb: .compress),
                      "Compress 1 File")
        T.expectEqual(BatchStatus.primaryTitle(isBusy: false, done: 0, total: 0, queued: 12, verb: .rename),
                      "Rename 12 Files")
        // Running: names the file being worked on, clamped to the total.
        T.expectEqual(BatchStatus.primaryTitle(isBusy: true, done: 0, total: 5, queued: 4, verb: .compress),
                      "Stop (1 of 5)")
        T.expectEqual(BatchStatus.primaryTitle(isBusy: true, done: 4, total: 5, queued: 0, verb: .compress),
                      "Stop (5 of 5)")
        T.expectEqual(BatchStatus.primaryTitle(isBusy: true, done: 0, total: 1, queued: 0, verb: .compress),
                      "Stop")
    }

    T.run("a stopped batch reads as a count, never as an error") {
        T.expectEqual(BatchStatus.stopNote(done: 0, total: 3, stillStaged: 3, verb: .compress),
                      "Stopped before anything was compressed. 3 files still staged.")
        T.expectEqual(BatchStatus.stopNote(done: 2, total: 5, stillStaged: 3, verb: .compress),
                      "Stopped after 2 of 5. 3 files still staged.")
        T.expectEqual(BatchStatus.stopNote(done: 1, total: 2, stillStaged: 1, verb: .compress),
                      "Stopped after 1 of 2. 1 file still staged.")
        // The rename pane gets the same sentences in its own verb.
        T.expectEqual(BatchStatus.stopNote(done: 0, total: 400, stillStaged: 400, verb: .rename),
                      "Stopped before anything was renamed. 400 files still staged.")
        T.expectEqual(BatchStatus.stopNote(done: 12, total: 400, stillStaged: 388, verb: .rename),
                      "Stopped after 12 of 400. 388 files still staged.")
        // Nothing completed: every failure already carries its own error line,
        // so there is no duplicate success-shaped note.
        T.expectNil(BatchStatus.doneNote(completed: 0, verb: .compress))
        T.expectEqual(BatchStatus.doneNote(completed: 1, verb: .compress), "Compressed 1 file.")
        T.expectEqual(BatchStatus.doneNote(completed: 4, verb: .compress), "Compressed 4 files.")
        T.expectEqual(BatchStatus.doneNote(completed: 3, verb: .rename), "Renamed 3 files.")
    }

    T.run("the batch save report distinguishes a stop from a failure") {
        T.expectEqual(BatchStatus.deliveryNote(saved: 3, failed: 0, cancelled: false), "Saved 3.")
        T.expectEqual(BatchStatus.deliveryNote(saved: 3, failed: 1, cancelled: false),
                      "Saved 3, 1 couldn't be written.")
        T.expectEqual(BatchStatus.deliveryNote(saved: 0, failed: 0, cancelled: true),
                      "Stopped before anything was written.")
        T.expectEqual(BatchStatus.deliveryNote(saved: 2, failed: 0, cancelled: true),
                      "Saved 2, stopped early.")
        T.expectEqual(BatchStatus.deliveryNote(saved: 0, failed: 0, cancelled: false),
                      "Nothing to save.")
    }
}
#endif
