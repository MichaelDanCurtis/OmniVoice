import XCTest
@testable import OmniVoiceCore

final class OmniAIToolKitTests: XCTestCase {
    func testVoiceFlowNodeCatalogCoversEveryLibraryNode() {
        let catalogKinds = Set(VoiceFlowNodeCatalog.allSpecs.map(\.kind))
        let libraryKinds = Set(VoiceMacroStepKind.libraryCases)
        XCTAssertEqual(catalogKinds, libraryKinds, "Every active VoiceMacroStepKind must have a VoiceFlowNodeCatalog entry")
        XCTAssertFalse(catalogKinds.contains(.sendToInferno))

        let summary = VoiceFlowNodeCatalog.promptCatalogSummary()
        for kind in VoiceMacroStepKind.libraryCases {
            XCTAssertTrue(summary.contains(kind.rawValue), "Catalog summary missing \(kind.rawValue)")
        }
        for token in ["{{input}}", "{{previous}}", "{{selection}}", "{{clipboard}}", "{{window_context}}", "{{date}}"] {
            XCTAssertTrue(summary.contains(token), "Catalog summary missing template variable \(token)")
        }
    }

    func testToolRegistrySurfacesExposeExpectedTools() {
        let askTools = Set(OmniAIToolRegistry.tools(for: .askAIWorkspace).map(\.name))
        XCTAssertTrue(askTools.contains("list_node_library"))
        XCTAssertTrue(askTools.contains("create_voice_flow"))
        XCTAssertTrue(askTools.contains("create_note"))
        XCTAssertTrue(askTools.contains("add_dictionary_term"))
        XCTAssertTrue(askTools.contains("send_to_ember"))

        let convoTools = Set(OmniAIToolRegistry.tools(for: .conversationChat).map(\.name))
        XCTAssertTrue(convoTools.contains("create_note"))
        XCTAssertTrue(convoTools.contains("send_to_ember"))

        let studioTools = Set(OmniAIToolRegistry.tools(for: .voiceFlowStudio).map(\.name))
        XCTAssertEqual(studioTools, Set(["replace_flow", "add_node", "update_node", "remove_node", "move_node", "set_flow_metadata"]))

        let studioPrompt = OmniAIToolRegistry.voiceFlowStudioSystemPrompt()
        XCTAssertTrue(studioPrompt.contains("captureScreenshot"))
        XCTAssertTrue(studioPrompt.contains("replace_flow"))
    }

    func testParserExtractsFencedOmniToolBlocksAndPreservesProse() {
        let response = """
        I built a Spanish translation flow for your highlighted text!

        ```omnitool
        {"calls": [
          {"tool": "replace_flow", "arguments": {
            "name": "Translate Selection",
            "triggers": ["translate selection"],
            "steps": [
              {"kind": "captureSelectedText", "template": ""},
              {"kind": "translateText", "template": "Spanish"},
              {"kind": "copyToClipboard", "template": "{{previous}}"}
            ]
          }}
        ]}
        ```
        """

        let parsed = OmniAIToolParser.parse(response)
        XCTAssertEqual(parsed.cleanText, "I built a Spanish translation flow for your highlighted text!")
        XCTAssertEqual(parsed.calls.count, 1)
        XCTAssertEqual(parsed.calls.first?.name, "replace_flow")
        XCTAssertEqual(parsed.calls.first?.arguments["name"] as? String, "Translate Selection")
    }

    func testParserLeavesPlainProseUntouchedAndHandlesRawJSONFallback() {
        let prose = "Use Capture Selected Text followed by Translate Text and Copy to Clipboard."
        let proseParsed = OmniAIToolParser.parse(prose)
        XCTAssertEqual(proseParsed.cleanText, prose)
        XCTAssertTrue(proseParsed.calls.isEmpty)

        let rawJSON = #"{"calls": [{"tool": "create_note", "arguments": {"title": "Ideas", "body": "- Ship"}}]}"#
        let rawParsed = OmniAIToolParser.parse(rawJSON)
        XCTAssertEqual(rawParsed.cleanText, "")
        XCTAssertEqual(rawParsed.calls.count, 1)
        XCTAssertEqual(rawParsed.calls.first?.name, "create_note")
    }
}
