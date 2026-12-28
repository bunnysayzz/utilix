import Foundation
#if DEBUG
@testable import UtilixCore

func runConverterAndRankingTests() {

    // MARK: Ranked search scoring

    T.run("ranking: exact beats prefix beats substring beats subsequence") {
        let text = "keep awake prevent mac from sleeping caffeinate nosleep"
        let exact = try! T.unwrap(SearchMatching.score("keep awake", in: text))
        let prefix = try! T.unwrap(SearchMatching.score("keep", in: text))
        let substring = try! T.unwrap(SearchMatching.score("sleep", in: text))
        let subsequence = try! T.unwrap(SearchMatching.score("kpawk", in: text))
        T.expect(exact > prefix, "exact should outrank prefix")
        T.expect(prefix > substring, "prefix should outrank plain substring")
        T.expect(substring > subsequence, "contiguous match should outrank subsequence")
    }

    T.run("ranking: word-boundary substring beats mid-word substring") {
        let boundary = try! T.unwrap(SearchMatching.score("clip", in: "clipboard history"))
        let midWord = try! T.unwrap(SearchMatching.score("oard", in: "clipboard history"))
        T.expect(boundary > midWord, "match at a word start should score higher")
    }

    T.run("ranking: typo tolerance") {
        T.expect(SearchMatching.score("snippts", in: "snippets saved") != nil, "small typo should still match")
        let typo = try! T.unwrap(SearchMatching.score("snippts", in: "snippets saved"))
        let clean = try! T.unwrap(SearchMatching.score("snippet", in: "snippets saved"))
        T.expect(clean > typo, "clean query should outrank the typo")
    }

    T.run("ranking: nonsense and too-short queries fail") {
        T.expectNil(SearchMatching.score("xqwz", in: "keep awake"))
        T.expectNil(SearchMatching.score("", in: "keep awake"))
        T.expectNil(SearchMatching.score("longquerythatexceeds", in: "keep"))
    }

    T.run("ranking: order matters for subsequence") {
        T.expectNil(SearchMatching.score("awakek", in: "keep awake"))
        T.expect(SearchMatching.score("kpawk", in: "keep awake") != nil)
    }

    T.run("ranking: single-token command score equals the legacy path") {
        // The K refactor must not move any existing one-word behavior.
        let legacy = try! T.unwrap(SearchMatching.score(
            "clip", in: "Clipboard Clipboard history clipboards"))
        let single = try! T.unwrap(SearchMatching.commandScore(
            query: "clip", title: "Clipboard", subtitle: "Clipboard history",
            keywords: ["clipboards"]))
        T.expectEqual(single, legacy)
    }

    T.run("ranking: multi-token requires every token, title first") {
        let both = SearchMatching.commandScore(
            query: "clipboard history", title: "Clipboard",
            subtitle: "Clipboard history", keywords: ["clipboard", "paste"])
        let missing = SearchMatching.commandScore(
            query: "clipboard zzz", title: "Clipboard",
            subtitle: "Clipboard history", keywords: ["clipboard", "paste"])
        T.expect(both != nil)
        T.expectNil(missing, "a token that lands nowhere kills the match")
        let titleHit = try! T.unwrap(SearchMatching.commandScore(
            query: "alpha beta", title: "alpha", subtitle: "zzz",
            keywords: ["beta"]))
        let flipped = try! T.unwrap(SearchMatching.commandScore(
            query: "alpha beta", title: "zzz", subtitle: "alpha",
            keywords: ["beta"]))
        T.expect(titleHit > flipped, "title field outranks subtitle")
    }

    // MARK: Converter engine, data, time, temperature

    T.run("converter: data units (binary convention)") {
        let r = try! T.unwrap(ConverterEngine.convert("512 mb in gb"))
        T.expectEqual(Double(r.answer), 0.5, "512 MB = 0.5 GB")
        T.expectEqual(r.answerSuffix, "GB")
        T.expectEqual(r.copyText, "0.5 GB")
        T.expectFalse(r.isApproximate)
    }

    T.run("converter: glued number+unit") {
        let r = try! T.unwrap(ConverterEngine.convert("1024kb in mb"))
        T.expectEqual(Double(r.answer), 1.0, "1024 KB = 1 MB")
    }

    T.run("converter: time") {
        let r = try! T.unwrap(ConverterEngine.convert("90 min in h"))
        T.expectEqual(Double(r.answer), 1.5)
        T.expectEqual(r.answerSuffix, "h")
    }

    T.run("converter: temperature both ways") {
        let f = try! T.unwrap(ConverterEngine.convert("100 c to f"))
        T.expectEqual(Double(f.answer), 212.0)
        let c = try! T.unwrap(ConverterEngine.convert("32 f in c"))
        T.expectEqual(Double(c.answer), 0.0)
        let k = try! T.unwrap(ConverterEngine.convert("0 c in k"))
        T.expectClose(Double(k.answer)!, 273.15, accuracy: 0.001)
    }

    // MARK: Converter engine, lengths, mass, speed, volume

    T.run("converter: length") {
        let r = try! T.unwrap(ConverterEngine.convert("5 mi in km"))
        T.expectClose(Double(r.answer)!, 8.04672, accuracy: 0.001)
    }

    T.run("converter: mass (pound resolves to weight, not currency)") {
        let r = try! T.unwrap(ConverterEngine.convert("10 pounds in kg"))
        T.expectClose(Double(r.answer)!, 4.5359237, accuracy: 0.0001)
        T.expectEqual(r.answerSuffix, "kg")
    }

    T.run("converter: speed") {
        let r = try! T.unwrap(ConverterEngine.convert("60 mph in kmh"))
        T.expectClose(Double(r.answer)!, 96.56064, accuracy: 0.01)
    }

    T.run("converter: volume and two-word unit") {
        let r = try! T.unwrap(ConverterEngine.convert("1 gal in l"))
        T.expectClose(Double(r.answer)!, 3.785411784, accuracy: 0.0001)
        let oz = try! T.unwrap(ConverterEngine.convert("1 fl oz in ml"))
        T.expectClose(Double(oz.answer)!, 29.5735295625, accuracy: 0.0001)
    }

    // MARK: Converter engine, number bases

    T.run("converter: number bases") {
        let hex = try! T.unwrap(ConverterEngine.convert("255 in hex"))
        T.expectEqual(hex.answer, "0xFF")
        T.expectEqual(hex.copyText, "0xFF")
        let dec = try! T.unwrap(ConverterEngine.convert("0xff in decimal"))
        T.expectEqual(dec.answer, "255")
        let bin = try! T.unwrap(ConverterEngine.convert("0b101 in decimal"))
        T.expectEqual(bin.answer, "5")
        let toBin = try! T.unwrap(ConverterEngine.convert("10 in binary"))
        T.expectEqual(toBin.answer, "0b1010")
    }

    // MARK: Converter engine, currency

    T.run("converter: currency with live rates") {
        let r = try! T.unwrap(ConverterEngine.convert("100 usd in eur", fxRates: ["usd": 1.0, "eur": 0.92]))
        T.expectClose(Double(r.answer)!, 92.0, accuracy: 0.001)
        T.expectFalse(r.isApproximate)
        T.expectEqual(r.answerSuffix, "EUR")
        T.expectEqual(r.copyText, "92 EUR")
        T.expect(r.detail.contains("live"), "detail should say live rates")
    }

    T.run("converter: partly-live currency is flagged approximate") {
        let r = try! T.unwrap(ConverterEngine.convert("100 usd in eur", fxRates: ["eur": 0.92]))
        T.expectClose(Double(r.answer)!, 92.0, accuracy: 0.001)
        T.expect(r.isApproximate, "missing usd in live table means not fully live")
    }

    T.run("converter: currency fallback is flagged approximate") {
        let r = try! T.unwrap(ConverterEngine.convert("100 eur in usd"))
        T.expect(r.isApproximate, "fallback snapshot must be flagged approximate")
        let rate = try! T.unwrap(ConverterEngine.fallbackRatesUSD["eur"])
        T.expectClose(Double(r.answer)!, 100.0 / rate, accuracy: 0.001)
        T.expect(r.detail.contains("approximate"), "detail should say approximate rates")
    }

    T.run("converter: currency needs a valid from and to") {
        T.expectNil(ConverterEngine.convert("100 usd in miles"))
        T.expectNil(ConverterEngine.convert("100 banana in eur"))
        T.expectNil(ConverterEngine.convert("usd in eur"))
    }

    // MARK: Converter engine, garbage in, nothing out

    T.run("converter: non-conversion queries return nil") {
        T.expectNil(ConverterEngine.convert("hello world"))
        T.expectNil(ConverterEngine.convert("512"))
        T.expectNil(ConverterEngine.convert(""))
        T.expectNil(ConverterEngine.convert("123 xyz in abc"))
    }

    T.run("converter: number formatting trims noise") {
        T.expectEqual(ConverterEngine.formatNumber(512), "512")
        T.expectEqual(ConverterEngine.formatNumber(0.5), "0.5")
        T.expectEqual(ConverterEngine.formatNumber(193.121), "193.121")
    }
}
#endif
