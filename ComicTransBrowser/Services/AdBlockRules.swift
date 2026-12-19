import Foundation
import WebKit

enum AdBlockRules {
    private static let ruleListIdentifier = "ComicTransAdBlockListV1"

    private static let rulesJSON = #"""
    [
      {
        "trigger": {
          "url-filter": ".*",
          "if-domain": ["*doubleclick.net", "*googlesyndication.com", "*googleadservices.com", "*popads.net", "*popcash.net", "*exoclick.com", "*juicyads.com", "*trafficjunky.net", "*propellerads.com", "*adsterra.com", "*hilltopads.net", "*tsyndicate.com", "*onclickalgo.com", "*magsrv.com", "*realsrv.com", "*clksite.com", "*acscdn.com"],
          "load-type": ["third-party"]
        },
        "action": { "type": "block" }
      },
      {
        "trigger": {
          "url-filter": "https?://([a-z0-9-]+\\.)*(doubleclick\\.net|googlesyndication\\.com|popads\\.net|popcash\\.net|exoclick\\.com|juicyads\\.com|trafficjunky\\.net|propellerads\\.com|hilltopads\\.net|tsyndicate\\.com|magsrv\\.com|realsrv\\.com|onclickalgo\\.com)/.*"
        },
        "action": { "type": "block" }
      }
    ]
    """#

    @MainActor
    static func apply(to controller: WKUserContentController, enabled: Bool) async {
        controller.removeAllContentRuleLists()
        guard enabled, let store = WKContentRuleListStore.default() else { return }

        if let existing = await lookUpRuleList(in: store, id: ruleListIdentifier) {
            controller.add(existing)
            return
        }

        if let compiled = await compileRuleList(in: store, id: ruleListIdentifier, json: rulesJSON) {
            controller.add(compiled)
        }
    }

    @MainActor
    private static func lookUpRuleList(in store: WKContentRuleListStore, id: String) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            store.lookUpContentRuleList(forIdentifier: id) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }

    @MainActor
    private static func compileRuleList(in store: WKContentRuleListStore, id: String, json: String) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }
}
