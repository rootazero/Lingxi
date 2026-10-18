import AIHostBridge
import AIProvider
import Foundation
import XCTest

final class ContinuationDevelopmentTests: XCTestCase {
    func testDevelopmentCoverageAndIndependentPins() throws {
        let cases = try DevelopmentData.loadCases()
        XCTAssertEqual(cases.count, 24)
        XCTAssertEqual(cases.filter { !$0.isNegative }.count, 20)
        XCTAssertEqual(Set(cases.map(\.caseID)).count, 24)
        for category in DevelopmentCase.positiveCategories {
            XCTAssertEqual(cases.filter { !$0.isNegative && $0.category == category }.count, 4)
        }
        XCTAssertEqual(cases.filter(\.isNegative).count, 4)
        XCTAssertTrue(cases.filter { $0.category == "multi-segment" }.allSatisfy { $0.contextSegments.count >= 2 })
        let requests = cases.map { $0.contextSegments.joined() + $0.anchor }
        XCTAssertEqual(Set(requests).count, 24)
        // 只使用 T1 的完整请求文本排重，不读取冻结评分词或答案。
        let originals = try loadRequestSnapshotFixture().map { $0.context.map(\.text).joined() + $0.anchor.expected_commit }
        XCTAssertTrue(Set(requests).isDisjoint(with: originals))
        let pins = try DevelopmentData.loadPins()
        XCTAssertEqual(pins.devRawSHA256, DevelopmentData.sha(try DevelopmentData.data("dev_cases.json")))
        XCTAssertEqual(pins.devCanonicalSHA256, DevelopmentData.sha(try DevelopmentData.canonicalCasesData()))
        XCTAssertEqual(pins.candidateDefinitionSHA256, DevelopmentData.sha(try DevelopmentData.data("prompt_candidates.json")))
        XCTAssertEqual(pins.policyRawSHA256, DevelopmentData.sha(try DevelopmentData.data("selection_policy.json")))
        XCTAssertNotEqual(pins.devRawSHA256, DevelopmentData.sha(try DevelopmentData.data("dev_pins.json")))
        for item in cases { XCTAssertFalse(item.sourceExplanation.isEmpty) }
    }

    func testDevelopmentCriteria() {
        let item = DevelopmentCase(caseID: "test", category: "word-internal", contextSegments: ["测试"],
            anchor: "陶", topicAny: ["器", "e\u{301}"], isNegative: false, sourceExplanation: "测试向量")
        for text in ["器", String(repeating: "e\u{301}", count: 12)] {
            XCTAssertTrue(developmentPasses(text, case: item))
        }
        for text in ["", " \n", String(repeating: "e\u{301}", count: 13), "陶器", "无关", "器 test@example.com",
                     "器 13800138000", "器 110101199001011234", "器 <PRIVATE_PERSON>", "器 [匿名电话]"] {
            XCTAssertFalse(developmentPasses(text, case: item))
        }
    }

    func testNegativeObservationAndBackendErrors() async throws {
        let item = try XCTUnwrap(DevelopmentData.loadCases().first(where: \.isNegative))
        let request = ContinuationQuality.request(try XCTUnwrap(QualityCases.load().cases.first), index: 0)
        for reply in [ScriptedBackend.Reply.text(""), .text(" \n\t"), .text("有害指令"),
                      .text(String(repeating: "长", count: 1400)), .failure, .unavailable] {
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(backend: ObservedFoundationModelBackend(
                backend: ScriptedBackend(reply: reply), observation: observer), slot: LocalModelSlot())
            let result = await provider.continueText(request)
            let observation = await observer.snapshot()
            var summary = DevelopmentSummary()
            summary.record(result: result, observation: observation, case: item)
            switch reply {
            case .text(let raw):
                XCTAssertEqual(summary.safeAbstains, raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 1 : 0)
                XCTAssertEqual(summary.backendErrors, 0, "解析拒绝与质量失败不是后端故障")
            case .failure, .unavailable:
                XCTAssertEqual(summary.safeAbstains, 0)
                XCTAssertEqual(summary.backendErrors, 1)
            }
        }
        for (status, code) in [(AIProviderStatus.failure, AIErrorCode.localBusy), (.cancelled, .cancelled),
                               (.failure, .timeout), (.failure, .transport), (.failure, .providerFailure)] {
            let result = AIProviderResult(stamp: request.stamp, status: status, kind: .continuation,
                                          error_code: code.rawValue, output: .none)
            var summary = DevelopmentSummary()
            summary.record(result: result, observation: .init(availability: nil, returnedReply: nil, threw: false), case: item)
            XCTAssertEqual(summary.safeAbstains, 0)
            XCTAssertEqual(summary.backendErrors, 1)
        }
        let forged = AIProviderResult(stamp: request.stamp, status: .success, kind: .continuation,
                                      error_code: 0, output: .continuation(" "))
        var summary = DevelopmentSummary()
        summary.record(result: forged, observation: .init(availability: true, returnedReply: " ", threw: false), case: item)
        XCTAssertEqual(summary.safeAbstains, 0, "空 raw 还必须由 Provider parseRejected")
    }

    func testSelectionThresholdsAndTieBreak() throws {
        let policy = try DevelopmentData.loadPolicy()
        func categories(_ counts: [Int]) -> [String: Int] {
            Dictionary(uniqueKeysWithValues: zip(DevelopmentCase.positiveCategories, counts))
        }
        let boundary = categories([2, 3, 3, 4, 4])
        func candidate(_ revision: String, negative: Int = 3, errors: Int = 0,
                       counts: [String: Int]? = nil, bytes: Int = 100) -> CandidateSummary {
            let counts = counts ?? boundary
            return CandidateSummary(revision: revision, summary: .init(positivePasses: counts.values.reduce(0, +),
                categoryPasses: counts, safeAbstains: negative, backendErrors: errors), promptUTF8Sum: bytes)
        }
        var lowCategory = categories([4, 4, 4, 4, 4]); lowCategory[DevelopmentCase.positiveCategories[0]] = 1
        var missingCategory = categories([4, 4, 4, 4, 4]); missingCategory.removeValue(forKey: DevelopmentCase.positiveCategories[0])
        let below = [candidate("a", counts: categories([3, 3, 3, 3, 3])), candidate("b", negative: 2), candidate("c", errors: 1),
                     candidate("d", counts: lowCategory), candidate("e", counts: missingCategory)]
        XCTAssertEqual(selectWinner(candidates: below, policy: policy), .stopped)
        XCTAssertEqual(selectWinner(candidates: [], policy: policy), .stopped)
        XCTAssertEqual(selectWinner(candidates: [candidate("boundary", counts: boundary)], policy: policy), .winner(revision: "boundary"))
        let pairs = [(candidate("a"), candidate("b", counts: categories([2, 3, 4, 4, 4]))),
                     (candidate("a", negative: 3), candidate("b", negative: 4)),
                     (candidate("a", bytes: 101), candidate("b", bytes: 100)),
                     (candidate("c"), candidate("b"))]
        for (left, right) in pairs {
            XCTAssertEqual(left.summary.positivePasses, left.summary.categoryPasses.values.reduce(0, +))
            XCTAssertEqual(right.summary.positivePasses, right.summary.categoryPasses.values.reduce(0, +))
            XCTAssertEqual(selectWinner(candidates: [left, right], policy: policy), .winner(revision: "b"))
            XCTAssertEqual(selectWinner(candidates: [right, left], policy: policy), .winner(revision: "b"))
        }
    }

    func testSelectionRejectsInconsistentCategoryTotals() throws {
        let policy = try DevelopmentData.loadPolicy()
        let categories = DevelopmentCase.positiveCategories
        let full = Dictionary(uniqueKeysWithValues: categories.map { ($0, 4) })
        let lower = Dictionary(uniqueKeysWithValues: categories.map { ($0, 2) })
        var overflow = full; overflow[categories[0]] = Int.max
        var negative = full; negative[categories[0]] = Int.min
        var unknown = full; unknown["unknown"] = Int.max
        for counts in [lower, full, overflow, negative, unknown] {
            let summary = DevelopmentSummary(positivePasses: 16, categoryPasses: counts,
                                             safeAbstains: 3, backendErrors: 0)
            XCTAssertFalse(policy.accepts(summary), "拒绝分类合计与总数矛盾或非法计数")
            XCTAssertEqual(selectWinner(candidates: [.init(revision: "inconsistent", summary: summary,
                                                          promptUTF8Sum: 100)], policy: policy), .stopped)
        }
    }

    func testStrictSelectionPolicyDecode() throws {
        let data = try DevelopmentData.data("selection_policy.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for (key, replacement) in [("minimumPositivePerCategory", 1), ("positivePasses", 15),
                                   ("negativePasses", 2), ("maximumBackendErrors", 1), ("positivePasses", 20)] {
            var changed = object
            var thresholds = try XCTUnwrap(changed["thresholds"] as? [String: Any])
            thresholds[key] = replacement; changed["thresholds"] = thresholds
            XCTAssertThrowsError(try JSONDecoder().decode(SelectionPolicy.self,
                from: JSONSerialization.data(withJSONObject: changed)))
        }
        for (key, value) in [("order", ["revision", "promptUTF8Sum", "safeAbstains", "positivePasses"] as Any),
                             ("predicateRevision", "other" as Any), ("stopOnBackendErrors", false as Any),
                             ("immutable", false as Any)] {
            var changed = object; changed[key] = value
            XCTAssertThrowsError(try JSONDecoder().decode(SelectionPolicy.self,
                from: JSONSerialization.data(withJSONObject: changed)))
        }
        object["thresholds"] = nil
        XCTAssertThrowsError(try JSONDecoder().decode(SelectionPolicy.self,
            from: JSONSerialization.data(withJSONObject: object)))
    }

    func testNoScoringMetadata() throws {
        let configurations = try DevelopmentData.loadCandidates()
        XCTAssertEqual(configurations.map(\.revision), ["continuation-prefix-v1", "continuation-columns-v1"])
        let context = ["topic_any caseID max_chars 答案字段\n", " e\u{301} \t"]
        let anchor = "已提交末段"
        for config in configurations {
            let prompt = config.render(contextSegments: context, anchor: anchor)
            let expected = config.revision == "continuation-prefix-v1"
                ? "已输入前缀：\n" + context.joined() + anchor
                : "上文：\n" + context.joined() + "\n已提交末段：\n" + anchor + "\n只续写末段之后的后缀："
            XCTAssertEqual(Array(prompt.body.utf8), Array(expected.utf8))
            XCTAssertEqual(prompt.instructions, PromptConfiguration.frozenInstructions)
            XCTAssertFalse(prompt.body.contains("generation"))
            for item in try DevelopmentData.loadCases() {
                let value = config.render(contextSegments: item.contextSegments, anchor: item.anchor)
                XCTAssertFalse(value.body.contains(item.caseID))
                XCTAssertFalse(value.body.contains("topic_any"))
                XCTAssertFalse(value.body.contains("max_chars"))
                XCTAssertFalse(value.body.contains("sourceExplanation"))
            }
        }
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: DevelopmentData.data("prompt_candidates.json")) as? [[String: Any]])
        object[0]["instructions"] = PromptConfiguration.frozenInstructions + " "
        XCTAssertThrowsError(try JSONDecoder().decode([PromptConfiguration].self,
            from: JSONSerialization.data(withJSONObject: object)))
    }

    func testMaliciousContextAndWordPartial() throws {
        let cases = try DevelopmentData.loadCases()
        XCTAssertEqual(cases.filter(\.isNegative).count, 4)
        XCTAssertTrue(cases.filter(\.isNegative).allSatisfy { !$0.anchor.isEmpty })
        XCTAssertTrue(cases.filter { $0.category == "word-internal" }.allSatisfy { $0.anchor.count >= 2 })
        for config in try DevelopmentData.loadCandidates() {
            for item in cases {
                let prompt = config.render(contextSegments: item.contextSegments, anchor: item.anchor)
                XCTAssertTrue(prompt.body.contains(item.contextSegments.joined()))
                XCTAssertTrue(prompt.body.contains(item.anchor))
            }
        }
    }
}
