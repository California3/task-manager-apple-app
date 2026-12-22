import Foundation

@main
struct CheckAskUserQuestion {
    static func main() throws {
        let source = """
        {"questions":[
            {"question":"Select one", "header":"Mode", "multiSelect":false,
             "options":[{"label":"Brief"},{"label":"Detailed","description":"More context"}]},
            {"question":"Which outputs?", "multi_select":true,
             "options":[{"label":"CSV"},{"label":"JSON"},{"label":"Text"}]}
        ]}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let payload = try decoder.decode(AskUserQuestionPayload.self, from: Data(source.utf8))
        precondition(payload.answer(for: [0: [1], 1: [2, 0]]) == "Mode: Detailed\nWhich outputs?: CSV, Text")
        precondition(payload.answer(for: [0: [0]]) == "Mode: Brief\nWhich outputs?: ")
        precondition(payload.answer(for: [:]) == nil)
        precondition(payload.answer(for: [0: [0, 1]]) == nil)
        precondition(payload.answer(for: [0: [0], 1: [99]]) == nil)
        precondition(payload.questions[0].options[1].description == "More context")
        let selection = try JSONDecoder().decode(RunnerQuestion.self, from: Data(
            #"{"id":"pi-1","method":"select","options":["A","B"]}"#.utf8
        ))
        precondition(selection.answer(.value("outside choices")) == nil)
        precondition(selection.answer(.confirmed(true)) == nil)
        let value = try JSONEncoder().encode(selection.answer(.value("B")))
        let valueFields = try JSONSerialization.jsonObject(with: value) as? [String: String]
        precondition(valueFields == ["id": "pi-1", "value": "B"])
        let confirmation = try JSONDecoder().decode(RunnerQuestion.self, from: Data(
            #"{"id":"pi-2","method":"confirm"}"#.utf8
        ))
        let confirmationWire = try JSONEncoder().encode(confirmation.answer(.confirmed(false)))
        let confirmationFields = try JSONSerialization.jsonObject(with: confirmationWire) as? [String: Any]
        precondition(confirmationFields?["confirmed"] as? Bool == false && confirmationFields?.count == 2)
        let editor = try JSONDecoder().decode(RunnerQuestion.self, from: Data(
            #"{"id":"pi-3","method":"editor","prefill":"Original"}"#.utf8
        ))
        precondition(editor.answer(.cancelled)?.cancelled == true)
        precondition(editor.answer(.value(""))?.value == "")
        print("AskUserQuestion radio/multi and Pi choice/confirmation/editor answer encodings passed")
    }
}
