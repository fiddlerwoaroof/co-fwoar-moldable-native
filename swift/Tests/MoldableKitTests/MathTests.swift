import XCTest

@testable import MoldableSwiftUI

/// MathML laid out natively (MathLayout), as KaTeX writes it: no KaTeX here, only its
/// markup.
@MainActor
final class MathTests: XCTestCase {
    func box(_ inner: String, display: Bool = false) throws -> MathBox {
        let head = display ? "<math display=\"block\">" : "<math>"
        let markup = head + "<semantics><mrow>\(inner)</mrow><annotation encoding=\"application/x-tex\">t</annotation></semantics></math>"
        let root = try XCTUnwrap(MathParser.parse(markup))
        return MathLayout.box(root, MathStyle(base: 20, display: false, level: 0))
    }

    func testAFractionStandsOnTheAxis() throws {
        let letter = try box("<mi>a</mi>")
        let fraction = try box("<mfrac><mi>a</mi><mi>b</mi></mfrac>")
        XCTAssertGreaterThan(fraction.ascent, letter.ascent)
        XCTAssertGreaterThan(fraction.descent, letter.descent, "the denominator is below the baseline")
        let displayed = try box("<mfrac><mi>a</mi><mi>b</mi></mfrac>", display: true)
        XCTAssertGreaterThan(displayed.ascent + displayed.descent, fraction.ascent + fraction.descent, "a displayed one is larger")
    }

    func testScriptsAreSmallerAndASubscriptTucksUnderAnItalicLetter() throws {
        let base = try box("<mi>T</mi>")
        let sub = try box("<msub><mi>T</mi><mi>n</mi></msub>")
        let sup = try box("<msup><mi>T</mi><mi>n</mi></msup>")
        XCTAssertGreaterThan(base.lean, 0, "an italic letter leans")
        XCTAssertLessThan(sub.width, sup.width, "a subscript sits under the lean, a superscript clears it")
        XCTAssertGreaterThan(sup.ascent, base.ascent)
        XCTAssertGreaterThan(sub.descent, base.descent)
    }

    func testOperatorsAreSpacedByWhatTheyAre() throws {
        let a = try box("<mi>a</mi>").width
        let b = try box("<mi>b</mi>").width
        let minus = try box("<mo>−</mo>").width
        let equals = MathLayout.text("=", MathStyle(base: 20, display: false, level: 0)).width
        let relation = try box("<mi>a</mi><mo>=</mo><mi>b</mi>").width - a - b - equals
        let binary = try box("<mi>a</mi><mo>−</mo><mi>b</mi>").width - a - b - minus
        let sign = try box("<mo>−</mo><mi>b</mi>").width - b - minus
        XCTAssertGreaterThan(relation, 8, "space on both sides of a relation")
        XCTAssertGreaterThan(binary, 6, "and of a binary operator")
        XCTAssertLessThan(sign, 1, "but not of a sign")
    }

    func testAFenceStretchesToWhatItEncloses() throws {
        let plain = try box("<mo stretchy=\"false\">(</mo><mi>a</mi><mo stretchy=\"false\">)</mo>")
        let tall = try box("<mo fence=\"true\">(</mo><mfrac><mi>a</mi><mi>b</mi></mfrac><mo fence=\"true\">)</mo>", display: true)
        XCTAssertGreaterThan(tall.ascent + tall.descent, (plain.ascent + plain.descent) * 1.5)
    }

    func testAFigureIsDrawnWithItsBaseline() throws {
        let markup =
            "<math><semantics><mrow><msub><mi>x</mi><mn>1</mn></msub></mrow>"
            + "<annotation encoding=\"application/x-tex\">x_1</annotation></semantics></math>"
        let figure = try XCTUnwrap(MathFigure.figure(mathml: markup, size: 16))
        XCTAssertEqual(figure.alt, "x_1", "its words are its source")
        XCTAssertGreaterThan(figure.descent, 0, "the subscript reaches below the baseline")
        XCTAssertEqual(CGFloat(figure.image.width), figure.width * figure.scale)
        XCTAssertNil(MathFigure.figure(mathml: "<span class=\"katex-error\">\\frac{</span>"), "no <math>: no figure")
    }
}
