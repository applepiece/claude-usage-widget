import Foundation
import Testing
@testable import UsageKit

struct CreditCardTests {
    private let locale = Locale(identifier: "en_GB")
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let now = parseISO("2026-12-07T12:00:00Z")!

    private func provider(granted: Double = 100, partial: Bool = false, staleDays: Int = 0,
                          extra: Double? = nil, estimated: Bool? = nil, estimatedSince: String? = nil,
                          renews: CreditExpiry? = nil, expiry: CreditExpiry? = nil,
                          spendSource: CreditSpendSource = .ledger, anchorAgeHours: Double? = nil,
                          anchorStale: Bool? = nil) -> CreditProvider {
        CreditProvider(id: "fixture-provider", label: "Example API", remaining: 75, granted: granted,
                       spendSource: partial ? .ledgerPartial : spendSource, anchorAt: "2026-12-07T00:00:00Z",
                       nextExpiry: expiry, console: "https://example.com/billing", staleDays: staleDays, extra: extra,
                       estimated: estimated, estimatedSince: estimatedSince, renews: renews,
                       anchorAgeHours: anchorAgeHours, anchorStale: anchorStale)
    }

    private func card(_ provider: CreditProvider, checker: CreditChecker? = nil) -> CreditCardPresentation {
        CreditCardPresentation(provider, now: now, checker: checker, locale: locale, timeZone: utc)
    }

    @Test func renewalFieldsDecodeValuesAndNulls() throws {
        let response = try JSONDecoder().decode(CreditsResponse.self, from: Data("""
        {"providers":[
          {"id":"estimated","label":"Example API","estimated":true,
           "estimated_since":"2026-12-09T00:00:00Z","renews":{"date":"2027-01-06","amount":100}},
          {"id":"exact","label":"Example API","estimated":false,"estimated_since":null,"renews":null},
          {"id":"null","label":"Example API","estimated":null,"estimated_since":null,"renews":null}
        ]}
        """.utf8))
        let estimated = response.providers[0]
        #expect(estimated.estimated == true)
        #expect(estimated.estimatedSince == "2026-12-09T00:00:00Z")
        #expect(estimated.renews?.date == "2027-01-06")
        #expect(estimated.renews?.amount == 100)
        #expect(response.providers[1].estimated == false)
        #expect(response.providers[1].estimatedSince == nil && response.providers[1].renews == nil)
        #expect(response.providers[2].estimated == nil)
    }

    @Test func cardShowsExactAmountFractionAndLiveStatus() {
        let value = card(provider())
        #expect(value.amountText == "$75.00")
        #expect(value.amountLine == "$75.00 left")
        #expect(value.fraction == 0.75)
        #expect(value.renewalLine == "of $100")
        #expect(value.purchasedLine == nil)
        #expect(value.statusKind == .ok)
        #expect(value.statusText == "Checked 7 Dec · usage tracked live")
        #expect(value.sourceLine == "Source: Envoy ledger")
        #expect(value.accessibilityLabel == "$75.00 left, of $100, Checked 7 Dec · usage tracked live, Source: Envoy ledger.")
    }

    @Test func statusPriorityAndQualifiersAreSharedWithMainRow() {
        let estimated = provider(partial: true, staleDays: 16, estimated: true,
                                 estimatedSince: "2026-12-09T00:00:00Z")
        let estimateCard = card(estimated)
        #expect(estimateCard.statusKind == .estimated)
        #expect(estimateCard.statusText == "Estimated: renewal on 9 Dec not confirmed")
        #expect(estimateCard.amountText == "≈$75.00")
        let row = CreditRowPresentation(estimated, updatedAt: now, now: now, locale: locale, timeZone: utc)
        #expect(row.amount == "≈$75.00")
        #expect(row.detail.contains("≈$75.00"))
        #expect(estimateCard.accessibilityLabel.contains("≈$75.00 left"))
        #expect(card(provider(estimated: true)).statusText == "Estimated: renewal not confirmed")

        let stale = card(provider(partial: true, staleDays: 16))
        #expect(stale.statusKind == .stale)
        #expect(stale.statusText == "Checked in console 16 days ago")
        #expect(card(provider(staleDays: 7)).statusKind == .stale)
        #expect(card(provider(staleDays: 6)).statusKind == .ok)
        let partial = card(provider(partial: true))
        #expect(partial.statusKind == .partial)
        #expect(partial.statusText == "Upper bound: some usage has unknown cost")
        #expect(partial.amountText == "≤$75.00")
        #expect(CreditFormatting.amount(75, estimated: true) == "≈$75.00")
    }

    @Test func renewalTakesPrecedenceOverExpiryAndPurchasedGetsItsOwnLine() {
        let renewal = CreditExpiry(date: "2027-01-06T00:00:00Z", amount: 100)
        let expiry = CreditExpiry(date: "2026-12-09T00:00:00Z", amount: 25)
        let value = card(provider(extra: 9.07, renews: renewal, expiry: expiry))
        #expect(value.renewalLine == "of $100 · renews 6 Jan (in 30 days)")
        #expect(value.purchasedLine == "+ $9.07 purchased balance")
        #expect(value.accessibilityLabel.contains(value.renewalLine))
        #expect(value.accessibilityLabel.contains(value.statusText))
        #expect(card(provider(expiry: expiry)).renewalLine == "of $100 · expires 9 Dec (in 2 days)")
        #expect(card(provider(granted: 0, renews: renewal)).renewalLine == "renews 6 Jan (in 30 days)")
        #expect(card(provider(granted: 0, expiry: expiry)).renewalLine == "expires 9 Dec (in 2 days)")
        #expect(card(provider(granted: 0)).renewalLine.isEmpty)
        #expect(card(provider(granted: 0)).fraction == 0)
        for extra in [0.0, -1, .nan, .infinity] {
            #expect(card(provider(extra: extra)).purchasedLine == nil)
        }
    }

    @Test func cardDatesUseLocalCalendarDaysAndHandlePastOrInvalidDates() throws {
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let value = CreditCardPresentation(provider(expiry: CreditExpiry(date: "2026-12-08", amount: 100)),
                                           now: now, locale: locale, timeZone: zone)
        #expect(value.renewalLine == "of $100 · expires 8 Dec (in 1 day)")
        #expect(card(provider(expiry: CreditExpiry(date: "2026-12-07", amount: 100)))
            .renewalLine == "of $100 · expires 7 Dec (today)")
        #expect(card(provider(expiry: CreditExpiry(date: "2026-12-06", amount: 100)))
            .renewalLine == "of $100 · expires 6 Dec (1 day ago)")
        #expect(card(provider(expiry: CreditExpiry(date: "bad", amount: 100))).renewalLine == "of $100")
        let invalid = try JSONDecoder().decode(CreditProvider.self, from: Data(
            #"{"id":"invalid","label":"Example API","error":"invalid grant"}"#.utf8))
        #expect(card(invalid).amountText == "—")
        #expect(card(invalid).statusKind == .stale)
        #expect(card(invalid).statusText == "invalid grant")
    }

    @Test func detailsExcludeGrantAndExpiryButRetainProvenance() {
        for date in ["2026-12-01", "2027-01-06"] {
            let items = CreditFormatting.detailItems(provider(expiry: CreditExpiry(date: date, amount: 100)),
                                                     updatedAt: now, now: now, locale: locale, timeZone: utc)
            #expect(!items.contains { $0.hasPrefix("Granted") || $0.hasPrefix("Next expiry") || $0.hasPrefix("Expired") })
            #expect(items.contains("Used since 7 Dec  $0.00"))
            #expect(items.contains("Source: bridge ledger"))
            #expect(items.contains { $0.hasPrefix("Updated") })
        }
    }

    @Test func balanceValidationRejectsNonfiniteOutOfRangeAndMalformedInput() {
        for text in ["0", "100000", "75.25", " 12.50 \n", "1e2"] {
            #expect(CreditBalanceUpdate.balance(from: text) != nil)
        }
        #expect(CreditBalanceUpdate.balance(from: " 12.50 \n") == 12.5)
        for text in ["", " ", "NaN", "nan", "inf", "-inf", "1e999", "-0.01", "100000.01", "$25", "1,25", "12abc"] {
            #expect(CreditBalanceUpdate.balance(from: text) == nil)
        }
    }

    @Test func requestEncodesOnlyChangedExpiryAsISOCalendarDate() throws {
        let initial = try #require(parseISO("2027-01-06T12:00:00Z"))
        let sameDay = try #require(parseISO("2027-01-06T18:00:00Z"))
        let unchanged = try #require(CreditBalanceUpdate(id: "fixture-provider", balanceText: "75.25",
                                                       expiry: sameDay, initialExpiry: initial, timeZone: utc))
        let unchangedJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(unchanged)) as? [String: Any])
        #expect(Set(unchangedJSON.keys) == ["id", "balance"])
        #expect(unchangedJSON["id"] as? String == "fixture-provider")
        #expect(unchangedJSON["balance"] as? Double == 75.25)
        let zone = try #require(TimeZone(secondsFromGMT: 7 * 3600))
        let selected = try #require(parseISO("2027-01-07T18:00:00Z"))
        let changed = try #require(CreditBalanceUpdate(id: "fixture-provider", balanceText: "0",
                                                     expiry: selected, initialExpiry: initial, timeZone: zone))
        let changedJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(changed)) as? [String: Any])
        #expect(Set(changedJSON.keys) == ["id", "balance", "expires"])
        #expect(changedJSON["expires"] as? String == "2027-01-08")
        #expect(changedJSON["balance"] as? Double == 0)
        #expect(CreditBalanceUpdate(id: "fixture-provider", balanceText: "nan", expiry: selected, initialExpiry: initial) == nil)
    }

    @Test func expiryPrefillUsesExpiryThenRenewalThenThirtyCalendarDays() throws {
        let expiry = CreditExpiry(date: "2026-12-09", amount: 50)
        let renewal = CreditExpiry(date: "2027-01-06", amount: 100)
        #expect(CreditBalanceUpdate.initialExpiry(for: provider(renews: renewal, expiry: expiry), now: now, timeZone: utc)
            == parseISO("2026-12-09T00:00:00Z"))
        #expect(CreditBalanceUpdate.initialExpiry(for: provider(renews: renewal), now: now, timeZone: utc)
            == parseISO("2027-01-06T00:00:00Z"))
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let beforeDST = try #require(parseISO("2026-10-20T12:00:00-07:00"))
        #expect(CreditBalanceUpdate.initialExpiry(for: provider(), now: beforeDST, timeZone: zone)
            == parseISO("2026-11-19T12:00:00-08:00"))
    }

    @Test func qaSamplesCoverEveryCardStatusWithFixtureData() {
        let samples = CreditSamples.providers(now: now)
        #expect(samples.map { card($0).statusKind } == [.estimated, .partial, .stale, .ok])
        #expect(samples.allSatisfy { !($0.org ?? "").contains("@") && !($0.account ?? "").contains("@") })
        let stale = card(samples[2], checker: CreditSamples.checker(now: now))
        #expect(stale.sourceLine == "Source: Admin cost report")
        #expect(!stale.sourceWarning)
        #expect(stale.checkerLine == "⚠️ Daily balance check has not run for 3 d")
    }

    @Test func settingsSummaryReusesCardAmountAndRenewalWithoutGrantOrProvenance() {
        let exact = card(provider())
        #expect(exact.balanceSummary == exact.amountLine)
        let estimated = card(provider(estimated: true))
        #expect(estimated.balanceSummary == "≈$75.00 left")
        let renewal = CreditExpiry(date: "2027-01-06", amount: 100)
        let renewed = card(provider(renews: renewal))
        #expect(renewed.balanceSummary == "$75.00 left · renews 6 Jan (in 30 days)")
        #expect(!renewed.balanceSummary.contains("of $100"))
        #expect(!renewed.balanceSummary.contains(renewed.statusText))
        let expiry = card(provider(expiry: CreditExpiry(date: "2026-12-09", amount: 100)))
        #expect(expiry.balanceSummary == "$75.00 left · expires 9 Dec (in 2 days)")
    }

    @Test func sourceLineNamesEachSpendSourceIncludingLegacyAliases() {
        let cases: [(CreditSpendSource, String)] = [
            (.anthropicCostReport, "Source: Admin cost report"), (.openAICosts, "Source: OpenAI costs"),
            (.costsAPI, "Source: OpenAI costs"), (.ledger, "Source: Envoy ledger"),
            (.ledgerPartial, "Source: Envoy ledger"), (.manual, "Source: Manual"),
        ]
        for (source, line) in cases {
            let value = card(provider(spendSource: source, anchorAgeHours: 4.75))
            #expect(value.sourceLine == line)
            #expect(!value.sourceWarning)
            #expect(value.checkerLine == nil)
        }
    }

    @Test func checkerAgesUseHoursBelow48AndWholeDaysFrom48() {
        for (hours, text) in [(0.0, "0 h"), (1.9, "1 h"), (47.99, "47 h"), (48.0, "2 d"), (71.99, "2 d"), (72.0, "3 d")] {
            let value = card(provider(anchorAgeHours: hours), checker: CreditChecker(
                lastRun: "2026-12-04T12:00:00Z", ageHours: hours, stale: true))
            #expect(value.sourceLine == "Source: Envoy ledger")
            #expect(value.checkerLine == "⚠️ Daily balance check has not run for \(text)")
        }
    }

    @Test func staleAnchorsKeepSourceSecondaryAndWarnInAccessibilityLabel() {
        for flag in [nil, false, true] as [Bool?] {
            let provider = provider(anchorAgeHours: 72, anchorStale: flag)
            let value = card(provider)
            #expect(!value.sourceWarning)
            #expect(value.sourceLine == "Source: Envoy ledger")
            let row = CreditRowPresentation(provider, updatedAt: now, now: now, locale: locale, timeZone: utc)
            #expect(row.accessibilityLabel == row.detail + (flag == true ? " ⚠️" : ""))
        }
    }

    @Test func checkerWarningsRequireStaleAndExcludeManualProviders() throws {
        for checker in [nil, CreditChecker(stale: false), CreditChecker()] as [CreditChecker?] {
            #expect(card(provider(), checker: checker).checkerLine == nil)
        }
        let never = CreditChecker(stale: true)
        let warning = card(provider(), checker: never)
        #expect(warning.checkerLine == "⚠️ Daily balance check has never run")
        #expect(warning.accessibilityLabel.contains("⚠️ Daily balance check has never run"))
        #expect(card(provider(spendSource: .manual), checker: never).checkerLine == nil)
        let manual = try JSONDecoder().decode(CreditProvider.self, from: Data(
            #"{"id":"custom","type":"manual","label":"Manual provider"}"#.utf8))
        #expect(card(manual, checker: never).checkerLine == nil)
        #expect(card(provider(spendSource: .manual, anchorAgeHours: 72, anchorStale: true), checker: never)
            .sourceLine == "Source: Manual")
    }

    @Test func sourceOmitsAnchorAgeWhileCheckerAgeFallsBackToTimestamp() throws {
        #expect(card(provider()).sourceLine == "Source: Envoy ledger")
        let checker = CreditChecker(lastRun: "2026-12-04T12:00:00Z", stale: true)
        #expect(card(provider(), checker: checker).checkerLine == "⚠️ Daily balance check has not run for 3 d")
        let missing = try JSONDecoder().decode(CreditProvider.self, from: Data(
            #"{"id":"old","label":"Legacy provider"}"#.utf8))
        #expect(card(missing).sourceLine == nil)
        let sourceOnly = try JSONDecoder().decode(CreditProvider.self, from: Data(
            #"{"id":"old","label":"Legacy provider","spend_source":"manual"}"#.utf8))
        #expect(card(sourceOnly).sourceLine == "Source: Manual")
        let ageOnly = try JSONDecoder().decode(CreditProvider.self, from: Data(
            #"{"id":"old","label":"Legacy provider","anchor_age_hours":48}"#.utf8))
        #expect(card(ageOnly).sourceLine == nil)
        let staleAnchorOnly = try JSONDecoder().decode(CreditProvider.self, from: Data(
            #"{"id":"old","label":"Legacy provider","anchor_at":"2026-12-04T12:00:00Z","anchor_stale":true}"#.utf8))
        #expect(card(staleAnchorOnly).sourceLine == nil)
        #expect(!card(staleAnchorOnly).sourceWarning)
        for invalid in [Double.nan, .infinity, -1, Double.greatestFiniteMagnitude] {
            #expect(card(provider(anchorAgeHours: invalid)).sourceLine == "Source: Envoy ledger")
        }
        #expect(card(provider(), checker: CreditChecker(lastRun: "invalid", stale: true))
            .checkerLine == "⚠️ Daily balance check is overdue")
    }

    @Test func menuModesCarryCheckerToCardsAndAppendOnlyAccessibilityWarning() {
        for mode in [CreditsDisplay.providers, .total] {
            for flag in [nil, false, true] as [Bool?] {
                for checker in [nil, CreditChecker(stale: false), CreditChecker(stale: true)] as [CreditChecker?] {
                    let section = CreditsMenuPresentation(providers: [provider(anchorStale: flag)], display: mode,
                                                          updatedAt: now, now: now, checker: checker, locale: locale, timeZone: utc)
                    let row = section.rows[0]
                    #expect(row.accessibilityLabel == row.detail + (flag == true || checker?.stale == true ? " ⚠️" : ""))
                    #expect(row.card.checkerLine == (checker?.stale == true ? "⚠️ Daily balance check has never run" : nil))
                    #expect(row.card.sourceLine == "Source: Envoy ledger")
                    #expect(!row.card.sourceWarning)
                    #expect(row.shortLabel == "Example" && row.amount == "$75.00")
                    #expect(!row.detail.contains("⚠️"))
                }
            }
        }
        let manual = CreditRowPresentation(provider(spendSource: .manual), updatedAt: now, now: now,
                                           checker: CreditChecker(stale: true), locale: locale, timeZone: utc)
        #expect(manual.accessibilityLabel == manual.detail + " ⚠️")
        #expect(manual.card.checkerLine == nil)
    }

}
