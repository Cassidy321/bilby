import BilbyEngines
import Foundation

struct ParameterDraft: Identifiable, Hashable {
    let id = UUID()
    var name: String
    var value: String

    init(name: String = "", value: String = "") {
        self.name = name
        self.value = value
    }

    init(_ parameter: Parameter) {
        self.init(name: parameter.name, value: parameter.value)
    }

    var parameter: Parameter? {
        let name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : Parameter(name, value)
    }
}

struct EngineDraft: Equatable {
    var name: String
    var model: String
    var parameters: [ParameterDraft]
    var uploadLimit: Int?

    init(_ engine: Engine) {
        name = engine.name
        model = engine.model
        parameters = engine.parameters.map(ParameterDraft.init)
        uploadLimit = engine.uploadLimit
    }

    var lacksName: Bool { trimmedName.isEmpty }
    var lacksModel: Bool { trimmedModel.isEmpty }

    func applied(to engine: Engine) -> Engine {
        var edited = engine
        if !lacksName { edited.name = trimmedName }
        if !lacksModel { edited.model = trimmedModel }
        edited.parameters = parameters.compactMap(\.parameter)
        edited.uploadLimit = uploadLimit
        return edited
    }

    mutating func follow(_ engine: Engine) {
        if applied(to: engine) != engine { self = EngineDraft(engine) }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    private var trimmedModel: String { model.trimmingCharacters(in: .whitespaces) }
}
