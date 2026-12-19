import XCTest
@testable import GymCoach

final class CoachEngineLoaderTests: XCTestCase {
    func testTheBundledEngineLoadsWithEveryExportTheWrapperCalls() throws {
        XCTAssertNoThrow(try CoachEngine())
        let url = try XCTUnwrap(Bundle.main.url(forResource: "engine", withExtension: "js"))
        let exports = try CoachEngine.script(fromModule: String(contentsOf: url, encoding: .utf8)).exports
        XCTAssertEqual(Set(CoachEngine.requiredExports).subtracting(exports), [])
    }

    func testExportKeywordsAreStrippedAndNamesCollected() throws {
        let source = """
        const STEP = 2;
        export function double(x) { return x * STEP; }
          export const half = (x) => x / STEP;
        // export is only a word in this comment
        """
        let module = try CoachEngine.script(fromModule: source)
        XCTAssertEqual(module.exports, ["double", "half"])
        XCTAssertFalse(module.script.contains("export function"))
        XCTAssertFalse(module.script.contains("export const"))
        XCTAssertTrue(module.script.contains("return { double: double, half: half };"))
    }

    func testModuleSyntaxTheHostCannotLoadIsRefused() {
        for source in ["export default function () {}", "export { a, b };", "import { x } from './x.js';", "export * from './y.js';"] {
            XCTAssertThrowsError(try CoachEngine.script(fromModule: source), source) { error in
                guard case .unsupportedSyntax = error as? CoachEngine.Failure else { return XCTFail("\(error)") }
            }
        }
    }

    func testAnEngineMissingAWrappedFunctionFailsToLoad() {
        XCTAssertThrowsError(try CoachEngine(source: "export function toUnit(v) { return v; }")) { error in
            guard case .missingExports(let names) = error as? CoachEngine.Failure else { return XCTFail("\(error)") }
            XCTAssertTrue(names.contains("planForDay"))
        }
    }

    func testTheModuleRunsInStrictMode() throws {
        let stubs = CoachEngine.requiredExports.map { "export function \($0)() { return null; }" }
        let source = (["export function leaks() { undeclared = 1; return true; }"] + stubs).joined(separator: "\n")
        let engine = try CoachEngine(source: source)
        XCTAssertThrowsError(try engine.call("leaks") as Bool) { error in
            guard case .javaScript = error as? CoachEngine.Failure else { return XCTFail("\(error)") }
        }
    }
}
