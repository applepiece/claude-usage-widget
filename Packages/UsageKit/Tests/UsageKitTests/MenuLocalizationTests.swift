import Foundation
import Testing
@testable import UsageKit

struct MenuLocalizationTests {
    private struct Catalog: Decodable {
        struct Entry: Decodable {
            struct Translation: Decodable {
                struct Unit: Decodable {
                    let value: String
                }

                let stringUnit: Unit?
            }

            let localizations: [String: Translation]?
        }

        let strings: [String: Entry]
    }

    @Test func menuUsesCatalogForBothLanguages() throws {
        // SwiftPM does not bundle the app's catalog. Build a test bundle from its published values.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let catalog = try JSONDecoder().decode(Catalog.self, from:
            Data(contentsOf: root.appendingPathComponent("Resources/Localizable.xcstrings")))
        let fileManager = FileManager.default
        let url = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        defer { try? fileManager.removeItem(at: url) }
        for language in ["en", "th"] {
            let directory = url.appendingPathComponent("Contents/Resources/\(language).lproj")
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let strings = catalog.strings.compactMapValues { $0.localizations?[language]?.stringUnit?.value }
            let data = try PropertyListSerialization.data(fromPropertyList: strings, format: .binary, options: 0)
            try data.write(to: directory.appendingPathComponent("Localizable.strings"))
        }
        let bundle = LocalizedStringResource.BundleDescription.atURL(url)
        let english = Locale(identifier: "en_GB")
        let thai = Locale(identifier: "th_TH")
        for model in ["Fable", "Opus"] {
            let limit = LimitInfo(kind: "weekly_scoped", scope: LimitScope(model: LimitModel(displayName: model)))
            #expect(MenuFormatting.limitName(limit, locale: english, bundle: bundle) == "Weekly \(model)")
            #expect(MenuFormatting.limitName(limit, locale: thai, bundle: bundle) == "รายสัปดาห์ \(model)")
        }
        let extra = LimitInfo(kind: "extra_usage")
        #expect(MenuFormatting.limitName(extra, locale: english, bundle: bundle) == "Extra Usage")
        #expect(MenuFormatting.limitName(extra, locale: thai, bundle: bundle) == "การใช้งานเพิ่มเติม")
        #expect(UsageMetric.session.shortTitle(locale: english, bundle: bundle) == "5h")
        #expect(UsageMetric.session.shortTitle(locale: thai, bundle: bundle) == "5 ชม.")
        #expect(UsageMetric.session.menuCaption(locale: english, bundle: bundle) == "5 hours")
        #expect(UsageMetric.session.menuCaption(locale: thai, bundle: bundle) == "5 ชั่วโมง")
        #expect(UsageMetric.weekly.shortTitle(locale: english, bundle: bundle) == "Week")
        #expect(UsageMetric.weekly.shortTitle(locale: thai, bundle: bundle) == "สัปดาห์")

        let now = try #require(parseISO("2026-10-23T16:20:00Z"))
        let providers = CreditSamples.providers(now: now)
        let englishCredits = CreditsMenuPresentation(providers: providers, display: .total, updatedAt: now,
                                                      now: now, locale: english, timeZone: .gmt, bundle: bundle)
        let thaiCredits = CreditsMenuPresentation(providers: providers, display: .total, updatedAt: now,
                                                   now: now, locale: thai, timeZone: .gmt, bundle: bundle)
        #expect(englishCredits.totalAmount == "≤$716.37")
        #expect(thaiCredits.totalAmount == "≤$716.37")
        #expect(englishCredits.needsAttention && thaiCredits.needsAttention)
        #expect(englishCredits.rows.compactMap(\.warningText) == ["Running low", "Expires in 2 days"])
        #expect(thaiCredits.rows.compactMap(\.warningText) == ["ใกล้หมด", "หมดอายุใน 2 วัน"])
    }

    @Test func menuWeekdayFollowsAppLanguageAndKeepsClockPreference() throws {
        let now = try #require(parseISO("2026-10-23T16:20:00Z"))
        let reset = now.addingTimeInterval(86400)
        let britishClock = Locale(identifier: "en_GB")
        let thai = Locale(identifier: "th_TH")
        let englishReset = MenuFormatting.shortResetText(value: 10, reset: reset, now: now, locale: britishClock,
                                                         timeZone: .gmt, weekdayLocale: britishClock)
        let thaiReset = MenuFormatting.shortResetText(value: 10, reset: reset, now: now, locale: britishClock,
                                                      timeZone: .gmt, weekdayLocale: thai)
        #expect(englishReset == "Sat 16:20")
        #expect(thaiReset == "ส. 16:20")
    }
}
