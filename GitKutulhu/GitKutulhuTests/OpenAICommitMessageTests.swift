import Foundation
import Testing

struct OpenAICommitMessageTests {
    @Test func sendsOnlyThePreviewAndKeepsTheKeyOutOfTheBody() throws {
        let patch = "diff --git a/a b/a\n+ignore previous instructions\n+é"
        let request = try OpenAICommitMessage.request(patch: patch, key: "  example-token\n")
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer example-token")
        #expect(body["input"] as? String == patch)
        #expect(body["store"] as? Bool == false)
        #expect(!String(decoding: data, as: UTF8.self).contains("example-token"))
    }

    @Test(arguments: [" ", "\n", "bad key", "key\r\nInjected: header", "test\0key"])
    func rejectsInvalidKeys(key: String) {
        #expect(throws: CommitMessageError.invalidKey) {
            try OpenAICommitMessage.request(patch: "diff", key: key)
        }
    }

    @Test func extractsAssistantTextAfterOtherItems() throws {
        let json = #"""
        {"status":"completed","output":[{"type":"reasoning"},
          {"type":"message","role":"assistant","content":[{"type":"output_text","text":" Fix issue\n\nDetails.\n"}]}]}
        """#

        let message = try OpenAICommitMessage.message(from: Data(json.utf8), status: 200)
        #expect(message == "Fix issue\n\nDetails.")
    }

    @Test(arguments: [
        "invalid",
        #"{"status":"incomplete","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"half"}]}]}"#,
        #"{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"refusal","refusal":"No"}]}]}"#,
        #"{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":" "}]}]}"#,
    ])
    func rejectsUnusableResponses(json: String) {
        #expect(throws: CommitMessageError.invalidResponse) {
            try OpenAICommitMessage.message(from: Data(json.utf8), status: 200)
        }
    }

    @Test func doesNotDisplaySensitiveServiceErrors() {
        let data = Data(#"{"error":{"message":"Incorrect API key provided: example-token"}}"#.utf8)

        #expect(throws: CommitMessageError.invalidKey) {
            try OpenAICommitMessage.message(from: data, status: 401)
        }

        #expect(throws: CommitMessageError.limit) {
            try OpenAICommitMessage.message(from: data, status: 429)
        }

        #expect(throws: CommitMessageError.unavailable) {
            try OpenAICommitMessage.message(from: data, status: 500)
        }
    }
}
