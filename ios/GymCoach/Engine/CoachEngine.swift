import Foundation
import GymCoachCore
import JavaScriptCore

/// Runs the repository's own `app/js/engine.js` in JavaScriptCore, so the app
/// and the web client share one implementation of the coaching maths. The file
/// is bundled by reference from `app/js`; there is no copy under `ios/`.
///
/// Not thread-safe: each owner (a screen model, a test) keeps its own instance.
final class CoachEngine {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case sourceNotBundled
        case unsupportedSyntax(String)
        case missingExports([String])
        case javaScript(String)
        case badResult(String)

        var description: String {
            switch self {
            case .sourceNotBundled: "engine.js is not in the app bundle"
            case .unsupportedSyntax(let line): "engine.js uses syntax the host cannot load: \(line)"
            case .missingExports(let names): "engine.js no longer exports \(names.joined(separator: ", "))"
            case .javaScript(let message): message
            case .badResult(let detail): "unexpected engine result: \(detail)"
            }
        }
    }

    /// Every function the typed wrapper calls. Loading fails if one disappears,
    /// rather than the screen failing later.
    static let requiredExports = [
        "toUnit", "incrementFor", "addIncrement", "restForSlot", "nextTarget",
        "planForDay", "nextDayIndex", "sessionComplete", "checkinDue", "deloadDue",
        "volumeVsTarget", "bodyStatus", "newWeighIns", "deloadAsked", "estimatedOneRepMax",
    ]

    private let context: JSContext

    convenience init(bundle: Bundle = .main) throws {
        guard let url = bundle.url(forResource: "engine", withExtension: "js") else {
            throw Failure.sourceNotBundled
        }
        try self.init(source: String(contentsOf: url, encoding: .utf8))
    }

    init(source: String) throws {
        let module = try Self.script(fromModule: source)
        let missing = Self.requiredExports.filter { !module.exports.contains($0) }
        guard missing.isEmpty else { throw Failure.missingExports(missing) }
        guard let context = JSContext() else { throw Failure.javaScript("JavaScriptCore did not start") }
        context.evaluateScript(module.script, withSourceURL: URL(string: "engine.js"))
        if let exception = context.exception {
            throw Failure.javaScript(exception.toString() ?? "engine.js failed to load")
        }
        self.context = context
    }

    /// JavaScriptCore runs scripts, not ES modules. The module body is wrapped in
    /// a strict-mode function, each `export` keyword is dropped, and the exported
    /// names are returned as an object. Any other module syntax is refused, so a
    /// change to engine.js that this cannot load fails a test instead of a screen.
    static func script(fromModule source: String) throws -> (script: String, exports: [String]) {
        var body: [String] = []
        var exports: [String] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let code = String(line.drop(while: { $0 == " " || $0 == "\t" }))
            if code.hasPrefix("import ") || code.hasPrefix("import{") || code.hasPrefix("import(") {
                throw Failure.unsupportedSyntax(line)
            }
            guard code.hasPrefix("export ") || code.hasPrefix("export{") || code.hasPrefix("export*") else {
                body.append(line)
                continue
            }
            let declaration = String(code.dropFirst("export ".count))
            guard code.hasPrefix("export "), let name = declaredName(declaration) else {
                throw Failure.unsupportedSyntax(line)
            }
            exports.append(name)
            body.append(declaration)
        }

        let table = exports.map { "\($0): \($0)" }.joined(separator: ", ")
        let script = """
        globalThis.__engine = (function () {
        'use strict';
        \(body.joined(separator: "\n"))
        return { \(table) };
        })();
        globalThis.__engineCall = function (name, args) {
          const fn = globalThis.__engine[name];
          if (typeof fn !== 'function') throw new Error('engine.js has no export ' + name);
          const out = fn.apply(null, JSON.parse(args));
          return out === undefined ? 'null' : JSON.stringify(out);
        };
        """
        return (script, exports)
    }

    private static func declaredName(_ declaration: String) -> String? {
        for keyword in ["async function ", "function ", "const ", "let ", "class "] where declaration.hasPrefix(keyword) {
            let name = declaration.dropFirst(keyword.count)
                .prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
            return name.isEmpty ? nil : String(name)
        }
        return nil
    }

    /// Arguments cross as JSON and the result comes back as JSON, so the engine
    /// sees exactly the plain data it sees in the browser.
    func call<Output: Decodable>(_ name: String, _ arguments: any Encodable...) throws -> Output {
        let encoder = JSONEncoder()
        var parts: [String] = []
        for argument in arguments {
            parts.append(String(decoding: try encoder.encode(argument), as: UTF8.self))
        }
        context.exception = nil
        let result = context.objectForKeyedSubscript("__engineCall")?
            .call(withArguments: [name, "[" + parts.joined(separator: ",") + "]"])
        if let exception = context.exception {
            context.exception = nil
            throw Failure.javaScript(exception.toString() ?? "\(name) threw")
        }
        guard let json = result?.toString() else { throw Failure.badResult(name) }
        do {
            return try JSONDecoder().decode(Output.self, from: Data(json.utf8))
        } catch {
            throw Failure.badResult("\(name): \(error)")
        }
    }
}
