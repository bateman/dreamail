import XCTest

final class MarkdownTests: XCTestCase {

    // MARK: - Detection

    func testLooksLikeMarkdownDetectsCommonMarkers() {
        XCTAssertTrue(Markdown.looksLikeMarkdown("Hello **world**"))
        XCTAssertTrue(Markdown.looksLikeMarkdown("# Title\n\nBody"))
        XCTAssertTrue(Markdown.looksLikeMarkdown("See `code` here"))
        XCTAssertTrue(Markdown.looksLikeMarkdown("Math $E=mc^2$ is fun"))
        XCTAssertTrue(Markdown.looksLikeMarkdown("- one\n- two"))
        XCTAssertTrue(Markdown.looksLikeMarkdown("[link](https://example.com)"))
        XCTAssertFalse(Markdown.looksLikeMarkdown("Just a plain email.\nTwo lines."))
        XCTAssertFalse(Markdown.looksLikeMarkdown(""))
        // Single list item / money prose must not force an HTML part.
        XCTAssertFalse(Markdown.looksLikeMarkdown("- Ron"))
        XCTAssertFalse(Markdown.looksLikeMarkdown("I owe you $5 and $10 total"))
    }

    func testNestedCodeInsideBoldDoesNotLeakPlaceholders() {
        let html = Markdown.toHTML("**see `x` here**")
        XCTAssertTrue(html.contains("<strong>"), html)
        XCTAssertTrue(html.contains("<code>x</code>"), html)
        XCTAssertFalse(html.contains("\u{FFFC}"), "placeholder leaked: \(html)")
    }

    func testMoneyAmountsAreNotMath() {
        let prose = "I owe you $5 and $10 total"
        XCTAssertFalse(Markdown.looksLikeMarkdown(prose))
        // Even if forced through toHTML (e.g. mixed with other markers), no math span.
        let html = Markdown.toHTML("Thanks!\n\n" + prose)
        XCTAssertFalse(html.contains("font-family:Cambria"), html)
        XCTAssertTrue(html.contains("$5"), html)
        XCTAssertTrue(html.contains("$10"), html)
    }

    func testLiteralObjectReplacementCharIsStripped() {
        let html = Markdown.toHTML("hi \u{FFFC}1\u{FFFC} there")
        XCTAssertFalse(html.contains("\u{FFFC}"))
        XCTAssertTrue(html.contains("hi 1 there") || html.contains("hi  there"))
    }

    func testUnclosedDisplayMathDoesNotSwallowBody() {
        let html = Markdown.toHTML("$$\nno closer\n\nStill here")
        XCTAssertTrue(html.contains("Still here"), html)
        // Opening line falls through as a paragraph, not a math div for the rest.
        XCTAssertFalse(html.contains("no closer</div>"), html)
    }

    func testLinkNormalizationParity() {
        let ok = Markdown.toHTML("[x](example.com:8080)")
        XCTAssertTrue(ok.contains("href=\"https://example.com:8080\""), ok)
        // Invalid scheme stays as escaped literal text, not an anchor.
        let bad = Markdown.toHTML("[x](javascript:alert(1))")
        XCTAssertFalse(bad.contains("<a href"), bad)
        XCTAssertTrue(bad.contains("[x](javascript:alert(1))"), bad)
    }

    // MARK: - Emphasis flanking

    /// A marker with a space on its inner side is not emphasis (CommonMark
    /// flanking rule). Before, "2 * 3 * 4" lost its asterisks in the HTML
    /// part and the recipient saw "2 3 4".
    func testSpacedAsterisksAndUnderscoresAreNotEmphasis() {
        for text in [
            "Total is 2 * 3 * 4 units",
            "2 ** 3 ** 4",
            "a _ b _ c",
            "a __ b __ c",
            "Rate: 5%* (see note*)",
            "Free shipping * and returns *",
            "*not closed *",
            "* not opened*",
        ] {
            let html = Markdown.inlineHTML(text)
            XCTAssertEqual(html, text, "must stay literal")
        }
        XCTAssertFalse(Markdown.looksLikeMarkdown("Total is 2 * 3 * 4 units"))
        XCTAssertFalse(Markdown.looksLikeMarkdown("a _ b _ c"))
        XCTAssertFalse(Markdown.looksLikeMarkdown("Rate: 5%* (see note*)"))
    }

    func testEmphasisStillRenders() {
        XCTAssertEqual(Markdown.inlineHTML("*word*"), "<em>word</em>")
        XCTAssertEqual(Markdown.inlineHTML("_word_"), "<em>word</em>")
        XCTAssertEqual(Markdown.inlineHTML("**two words**"), "<strong>two words</strong>")
        XCTAssertEqual(Markdown.inlineHTML("__two words__"), "<strong>two words</strong>")
        XCTAssertEqual(Markdown.inlineHTML("a *b c* d, (_e_)."), "a <em>b c</em> d, (<em>e</em>).")
        XCTAssertEqual(Markdown.inlineHTML("***both***"), "<em><strong>both</strong></em>")
        XCTAssertEqual(Markdown.inlineHTML("___both___"), "<em><strong>both</strong></em>")
        XCTAssertEqual(Markdown.inlineHTML("*a* and *b*"), "<em>a</em> and <em>b</em>")
        XCTAssertTrue(Markdown.looksLikeMarkdown("an *important* point"))
        XCTAssertTrue(Markdown.looksLikeMarkdown("an _important_ point"))
    }

    /// Identifiers, footnote marks, and URLs keep their characters.
    func testIdentifiersFootnotesAndURLsStayLiteral() {
        for text in [
            "set max_retry_count and min_delay_ms",
            "the _private_var field",
            "file_name_v2.txt",
            "Price is 5 USD* per unit",
            "5*3*2 = 30",
            "terms* and conditions* apply",
        ] {
            XCTAssertEqual(Markdown.inlineHTML(text), text)
            XCTAssertFalse(Markdown.looksLikeMarkdown(text), text)
        }
        // `__` inside a word is not bold.
        XCTAssertEqual(Markdown.inlineHTML("my__dunder__name"), "my__dunder__name")
        let url = Markdown.inlineHTML("see https://x.com/a_b_c/_d_?e=*f* now")
        XCTAssertTrue(url.contains(#"href="https://x.com/a_b_c/_d_?e=*f*""#))
        XCTAssertTrue(url.contains(">https://x.com/a_b_c/_d_?e=*f*</a>"))
        XCTAssertFalse(url.contains("<em>"))
    }

    /// The compose editor styles with these same patterns
    /// (ComposeBodyEditor), so the editor preview and the sent HTML agree.
    /// Groups: 1 = opening marker, 2 = content, 3 = closing marker.
    func testSharedEmphasisPatternsExposeMarkerAndContentGroups() throws {
        for (pattern, text, open, content) in [
            (Markdown.boldStarPattern, "x **a b** y", "**", "a b"),
            (Markdown.boldUnderscorePattern, "x __a b__ y", "__", "a b"),
            (Markdown.italicStarPattern, "x *a b* y", "*", "a b"),
            (Markdown.italicUnderscorePattern, "x _a b_ y", "_", "a b"),
        ] {
            let re = try NSRegularExpression(pattern: pattern)
            let ns = text as NSString
            let m = try XCTUnwrap(
                re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)))
            XCTAssertEqual(m.numberOfRanges, 4)
            XCTAssertEqual(ns.substring(with: m.range(at: 1)), open)
            XCTAssertEqual(ns.substring(with: m.range(at: 2)), content)
            XCTAssertEqual(ns.substring(with: m.range(at: 3)), open)
            let spaced = "2 * 3 * 4 _ 5 _ 6 ** 7 ** 8 __ 9 __"
            XCTAssertNil(re.firstMatch(
                in: spaced, range: NSRange(location: 0, length: (spaced as NSString).length)))
        }
    }

    // MARK: - Block rendering

    func testHeadingsBoldItalicCode() {
        let html = Markdown.toHTML("""
        # Hello
        ## Sub
        This is **bold** and *italic* and `code`.
        """)
        XCTAssertTrue(html.contains(#"<h1 dir="ltr">Hello</h1>"#))
        XCTAssertTrue(html.contains(#"<h2 dir="ltr">Sub</h2>"#))
        XCTAssertTrue(html.contains("<strong>bold</strong>"))
        XCTAssertTrue(html.contains("<em>italic</em>"))
        XCTAssertTrue(html.contains("<code>code</code>"))
    }

    func testListsAndQuote() {
        let html = Markdown.toHTML("""
        - alpha
        - beta

        1. one
        2. two

        > quoted line
        """)
        XCTAssertTrue(html.contains(#"<ul dir="ltr">"#))
        XCTAssertTrue(html.contains("<li>alpha</li>"))
        XCTAssertTrue(html.contains(#"<ol dir="ltr">"#))
        XCTAssertTrue(html.contains("<li>one</li>"))
        XCTAssertTrue(html.contains(#"<blockquote type="cite" dir="ltr">quoted line</blockquote>"#))
    }

    /// The plain part keeps the typed numbers, so the HTML part must too:
    /// "2. Agreed / 3. Not sure" answers questions 2 and 3, not 1 and 2.
    func testOrderedListKeepsItsFirstNumber() {
        let html = Markdown.toHTML("3. a\n4. b")
        XCTAssertEqual(html, #"<ol start="3" dir="ltr"><li>a</li><li>b</li></ol>"#)

        // A blank line ends a list; each run continues from its own number.
        let loose = Markdown.toHTML("**x**\n\n1. a\n\n2. b\n\n10. c")
        XCTAssertTrue(loose.contains(#"<ol dir="ltr"><li>a</li></ol>"#))
        XCTAssertTrue(loose.contains(#"<ol start="2" dir="ltr"><li>b</li></ol>"#))
        XCTAssertTrue(loose.contains(#"<ol start="10" dir="ltr"><li>c</li></ol>"#))

        // A list from 1 stays byte-identical to the earlier output.
        XCTAssertEqual(Markdown.toHTML("  1. a\n  2. b"),
                       #"<ol dir="ltr"><li>a</li><li>b</li></ol>"#)
        // 0 is a valid start. A number too large for Int has no start.
        XCTAssertTrue(Markdown.toHTML("0. a\n1. b").contains(#"<ol start="0" dir="ltr">"#))
        XCTAssertTrue(Markdown.toHTML("99999999999999999999999. a")
            .hasPrefix(#"<ol dir="ltr">"#))
    }

    func testFencedCodeBlock() {
        let html = Markdown.toHTML("""
        Intro

        ```swift
        let x = 1
        ```

        Outro
        """)
        XCTAssertTrue(html.contains(#"<pre dir="ltr"><code class="language-swift">let x = 1</code></pre>"#))
        XCTAssertTrue(html.contains(#"<p dir="ltr">Intro</p>"#))
        XCTAssertTrue(html.contains(#"<p dir="ltr">Outro</p>"#))
    }

    func testLinkAndStrikethrough() {
        let html = Markdown.toHTML("See [docs](https://a.com) and ~~old~~.")
        XCTAssertTrue(html.contains("<a href=\"https://a.com\" dir=\"ltr\">docs</a>"))
        XCTAssertTrue(html.contains("<del>old</del>"))
    }

    func testEscapesHTMLInPlainText() {
        let html = Markdown.toHTML("Use <script> & friends")
        XCTAssertTrue(html.contains("&lt;script&gt;"))
        XCTAssertTrue(html.contains("&amp; friends"))
        XCTAssertFalse(html.contains("<script>"))
    }

    // MARK: - Math

    func testInlineAndDisplayMath() {
        let inline = Markdown.toHTML("Energy $E=mc^2$ matters.")
        XCTAssertTrue(inline.contains("E=mc²") || inline.contains("E=mc"))
        XCTAssertTrue(inline.contains("font-family:Cambria"))

        let display = Markdown.toHTML("$$\\frac{a}{b}$$")
        // Stacked HTML fraction (not the old plain "(a)/(b)" approximation).
        XCTAssertTrue(display.contains("border-bottom:1px solid"))
        XCTAssertTrue(display.contains(">a</span>") || display.contains(">a<"))
        XCTAssertTrue(display.contains(">b</span>") || display.contains(">b<"))
        XCTAssertTrue(display.contains("text-align:center"))
    }

    func testPrettyMathCommands() {
        XCTAssertEqual(Markdown.prettyMath("\\alpha + \\beta"), "α + β")
        XCTAssertEqual(Markdown.prettyMath("x^2 + y^{10}"), "x² + y¹⁰")
        XCTAssertEqual(Markdown.prettyMath("\\frac{1}{2}"), "(1)/(2)")
        XCTAssertEqual(Markdown.prettyMath("x^{n+1}"), "xⁿ⁺¹")
        // Letters without unicode forms fall back to ^(…).
        XCTAssertEqual(Markdown.prettyMath("x^{ab}"), "x^(ab)")
    }

    func testMathToHTMLFractionAndScripts() {
        let frac = Markdown.mathToHTML("\\frac{a}{b}")
        XCTAssertTrue(frac.contains("border-bottom:1px solid"))
        XCTAssertTrue(frac.contains("a"))
        XCTAssertTrue(frac.contains("b"))
        XCTAssertFalse(frac.contains("(a)/(b)"))

        let nested = Markdown.mathToHTML("\\frac{1}{x^{n+1}}")
        // n+1 all map to unicode supers; multi-letter without maps uses <sup>.
        XCTAssertTrue(nested.contains("xⁿ⁺¹") || nested.contains("<sup>"))
        XCTAssertTrue(nested.contains("border-bottom:1px solid"))

        let multi = Markdown.mathToHTML("x^{ab}")
        XCTAssertTrue(multi.contains("<sup>ab</sup>") || multi.contains("<sup>"))

        let greek = Markdown.mathToHTML("\\alpha + \\beta")
        XCTAssertEqual(greek, "α + β")

        let sqrt = Markdown.mathToHTML("\\sqrt{x^2}")
        XCTAssertTrue(sqrt.contains("√"))
        XCTAssertTrue(sqrt.contains("x²") || sqrt.contains("x"))

        // Bare command scripts must not leave "pi" as plain text after `^\`.
        let bare = Markdown.mathToHTML("e^\\pi")
        XCTAssertTrue(bare.contains("π"), bare)
        XCTAssertFalse(bare.contains("pi"), bare)
        XCTAssertEqual(Markdown.prettyMath("e^\\pi"), "e^(π)")
        XCTAssertEqual(Markdown.prettyMath("x_\\alpha"), "x_(α)")
    }

    func testMathEscapesHTMLInBody() {
        let html = Markdown.mathToHTML("<script>")
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertTrue(html.contains("&lt;script&gt;"))
    }

    // MARK: - Editor helpers

    func testToggleWrapBold() {
        let (t1, s1) = Markdown.toggleWrap("hello", selection: NSRange(location: 0, length: 5),
                                           open: "**", close: "**")
        XCTAssertEqual(t1, "**hello**")
        XCTAssertEqual(s1, NSRange(location: 2, length: 5))

        let (t2, s2) = Markdown.toggleWrap(t1, selection: s1, open: "**", close: "**")
        XCTAssertEqual(t2, "hello")
        XCTAssertEqual(s2.location, 0)
        XCTAssertEqual(s2.length, 5)
    }

    func testToggleWrapEmptyInsertsMarkers() {
        let (t, s) = Markdown.toggleWrap("ab", selection: NSRange(location: 1, length: 0),
                                         open: "*", close: "*")
        XCTAssertEqual(t, "a**b")
        XCTAssertEqual(s, NSRange(location: 2, length: 0))
    }

    func testToggleLinePrefixHeading() {
        let src = "Title\nBody"
        let (t1, _) = Markdown.toggleLinePrefix(src, selection: NSRange(location: 0, length: 0),
                                                prefix: "# ")
        XCTAssertEqual(t1, "# Title\nBody")
        let (t2, _) = Markdown.toggleLinePrefix(t1, selection: NSRange(location: 0, length: 0),
                                                prefix: "# ")
        XCTAssertEqual(t2, "Title\nBody")
    }

    func testToggleLinePrefixHeadingLevelSwitch() {
        let src = "# Title"
        let (t, _) = Markdown.toggleLinePrefix(src, selection: NSRange(location: 0, length: 0),
                                               prefix: "## ")
        XCTAssertEqual(t, "## Title")
    }

    func testToggleLinePrefixEmptyLine() {
        let (t, _) = Markdown.toggleLinePrefix("", selection: NSRange(location: 0, length: 0),
                                               prefix: "# ")
        XCTAssertEqual(t, "# ")
    }

    func testToggleItalicDoesNotEatBoldMarkers() {
        let bold = "**hello**"
        // Select just "hello" (UTF-16: starts at 2, length 5).
        let (t, _) = Markdown.toggleWrap(bold, selection: NSRange(location: 2, length: 5),
                                         open: "*", close: "*")
        // Should wrap with italic, not strip one star from bold.
        XCTAssertEqual(t, "***hello***")
    }

    func testReplyQuoteStillRenders() {
        // Collapsed-quote path concatenates `> ` lines — they should become
        // a blockquote, not leak as raw text.
        let body = "Thanks!\n\n> On Mon, Ada wrote:\n> Hello"
        XCTAssertTrue(Markdown.looksLikeMarkdown(body))
        let html = Markdown.toHTML(body)
        XCTAssertTrue(html.contains("<blockquote"))
        XCTAssertTrue(html.contains("Thanks!"))
    }

    // MARK: - Gmail formatting chords (underline, numbered list, indent, remove)

    private func range(_ loc: Int, _ len: Int = 0) -> NSRange { NSRange(location: loc, length: len) }

    func testUnderlineWrapsAndRendersTheTags() {
        let r = Markdown.toggleWrap("say hi now", selection: range(4, 2), open: "<u>", close: "</u>")
        XCTAssertEqual(r.text, "say <u>hi</u> now")
        XCTAssertEqual(r.selection, range(7, 2))
        let back = Markdown.toggleWrap(r.text, selection: r.selection, open: "<u>", close: "</u>")
        XCTAssertEqual(back.text, "say hi now")
        XCTAssertEqual(Markdown.inlineHTML("say <u>hi</u> now"), "say <u>hi</u> now")
        XCTAssertEqual(Markdown.inlineHTML("**<u>x</u>** and <u>*y*</u>"),
                       "<strong><u>x</u></strong> and <u><em>y</em></u>")
        // Any other tag stays text.
        XCTAssertEqual(Markdown.inlineHTML("<b>x</b>"), "&lt;b&gt;x&lt;/b&gt;")
        XCTAssertTrue(Markdown.looksLikeMarkdown("a <u>b</u>"))
        XCTAssertFalse(Markdown.looksLikeMarkdown("a <u> b"))
    }

    func testNumberedListNumbersStripsAndReplacesBullets() {
        let numbered = Markdown.toggleNumberedList("a\nb\nc", selection: range(0, 3))
        XCTAssertEqual(numbered.text, "1. a\n2. b\nc")
        let all = Markdown.toggleNumberedList("a\nb\nc", selection: range(0, 5))
        XCTAssertEqual(all.text, "1. a\n2. b\n3. c")
        let stripped = Markdown.toggleNumberedList(all.text, selection: all.selection)
        XCTAssertEqual(stripped.text, "a\nb\nc")
        let fromBullets = Markdown.toggleNumberedList("- a\n- b", selection: range(0, 7))
        XCTAssertEqual(fromBullets.text, "1. a\n2. b")
        // A caret numbers its own line; a blank line in a selection is left.
        XCTAssertEqual(Markdown.toggleNumberedList("a\nb", selection: range(3)).text, "a\n1. b")
        XCTAssertEqual(Markdown.toggleNumberedList("a\n\nb", selection: range(0, 4)).text,
                       "1. a\n\n2. b")
        XCTAssertEqual(Markdown.toggleNumberedList("", selection: range(0)).text, "1. ")
        XCTAssertEqual(Markdown.toggleNumberedList("  a", selection: range(0)).text, "  1. a")
        XCTAssertTrue(Markdown.toHTML("1. a\n2. b").contains("<ol"))
    }

    func testIndentAddsAndRemovesTwoSpacesPerLine() {
        let more = Markdown.indentLines("a\nb", selection: range(0, 3), outdent: false)
        XCTAssertEqual(more.text, "  a\n  b")
        XCTAssertEqual(more.selection, range(0, 7))
        let less = Markdown.indentLines(more.text, selection: more.selection, outdent: true)
        XCTAssertEqual(less.text, "a\nb")
        // Caret: stays with its text; an empty line takes the spaces.
        XCTAssertEqual(Markdown.indentLines("ab", selection: range(1), outdent: false).selection,
                       range(3))
        XCTAssertEqual(Markdown.indentLines("", selection: range(0), outdent: false).text, "  ")
        // Nothing to remove: unchanged.
        let none = Markdown.indentLines("ab", selection: range(1), outdent: true)
        XCTAssertEqual(none.text, "ab")
        XCTAssertEqual(none.selection, range(1))
        // One space left over goes too, the caret never leaves its line.
        XCTAssertEqual(Markdown.indentLines(" ab", selection: range(0), outdent: true).text, "ab")
        XCTAssertEqual(Markdown.indentLines("a\n b", selection: range(2), outdent: true).selection,
                       range(2))
    }

    func testIndentedListItemsNestInTheHTML() {
        XCTAssertEqual(Markdown.toHTML("- a\n  - b\n  - c\n- d"),
                       #"<ul dir="ltr"><li>a<ul dir="ltr"><li>b</li><li>c</li></ul></li><li>d</li></ul>"#)
        XCTAssertEqual(Markdown.toHTML("1. a\n  - b"),
                       #"<ol dir="ltr"><li>a<ul dir="ltr"><li>b</li></ul></li></ol>"#)
        // A list indented as a whole is still one flat list.
        XCTAssertEqual(Markdown.toHTML("  - a\n- b"), #"<ul dir="ltr"><li>a</li><li>b</li></ul>"#)
        // A different kind on the same level starts a new list.
        XCTAssertEqual(Markdown.toHTML("- a\n1. b"),
                       #"<ul dir="ltr"><li>a</li></ul>"# + "\n" + #"<ol dir="ltr"><li>b</li></ol>"#)
    }

    func testIndentedParagraphKeepsItsIndentInTheHTML() {
        XCTAssertEqual(Markdown.toHTML("**a**\n\n  b"),
                       #"<p dir="ltr"><strong>a</strong></p>"# + "\n"
                       + #"<p dir="ltr">&nbsp;&nbsp;b</p>"#)
    }

    func testRemoveFormattingStripsInlineMarkers() {
        let text = "**bold** _it_ <u>un</u> ~~st~~ `a*b*` [l](https://example.com)"
        let r = Markdown.removeInlineFormatting(text, selection: range(0, text.utf16.count))
        XCTAssertEqual(r.text, "bold it un st a*b* [l](https://example.com)")
        XCTAssertEqual(r.selection, range(0, r.text.utf16.count))
        // Nested markers; a marker just outside the selected word goes too.
        XCTAssertEqual(Markdown.removeInlineFormatting("**_x_** y", selection: range(3, 1)).text,
                       "x y")
        // Only the selected lines.
        XCTAssertEqual(Markdown.removeInlineFormatting("**a**\n**b**", selection: range(2, 1)).text,
                       "a\n**b**")
        // A caret alone, and text without markers: unchanged.
        XCTAssertEqual(Markdown.removeInlineFormatting("**a**", selection: range(2)).text, "**a**")
        let plain = Markdown.removeInlineFormatting("a b", selection: range(0, 3))
        XCTAssertEqual(plain.text, "a b")
        XCTAssertEqual(plain.selection, range(0, 3))
    }

    func testRemoveFormattingOnlyTouchesTheSelectedSpans() {
        let text = "**Nota:** leggi *qui* e **subito**"
        let r = Markdown.removeInlineFormatting(text, selection: range(26, 6))
        XCTAssertEqual((text as NSString).substring(with: range(26, 6)), "subito")
        XCTAssertEqual(r.text, "**Nota:** leggi *qui* e subito")
        XCTAssertEqual((r.text as NSString).substring(with: r.selection), "subito")
        // A selection across two spans clears both, not the one outside.
        let two = Markdown.removeInlineFormatting(text, selection: range(10, 14))
        XCTAssertEqual(two.text, "**Nota:** leggi qui e **subito**")
    }

    func testRemoveFormattingLeavesUrlsLinksMathQuotesAndSignature() {
        for literal in ["https://example.com/_drafts_/x", "[t](https://example.com/__init__)",
                        "$a_1 + b_2$", "see `__x__`"] {
            let r = Markdown.removeInlineFormatting(literal, selection: range(0, literal.utf16.count))
            XCTAssertEqual(r.text, literal.replacingOccurrences(of: "`", with: ""), literal)
        }
        let body = "**a**\n> **q**\n-- \n**sig**"
        let r = Markdown.removeInlineFormatting(body, selection: range(0, body.utf16.count))
        XCTAssertEqual(r.text, "a\n> **q**\n-- \n**sig**")
    }

    func testUnderlineOverSeveralLinesWrapsEachLine() {
        let r = Markdown.toggleUnderline("a\n\nb < c", selection: range(0, 8))
        XCTAssertEqual(r.text, "<u>a</u>\n\n<u>b < c</u>")
        let back = Markdown.toggleUnderline(r.text, selection: r.selection)
        XCTAssertEqual(back.text, "a\n\nb < c")
        XCTAssertEqual(Markdown.toggleUnderline("a<b", selection: range(0, 3)).text, "<u>a<b</u>")
        XCTAssertEqual(Markdown.inlineHTML("<u>a<b</u>"), "<u>a&lt;b</u>")
    }

    func testSentPlainTextHasNoUnderlineTags() {
        XCTAssertEqual(Markdown.plainText("call <u>domani</u>, **ok** <u>x</u>"),
                       "call domani, *ok* x")
        XCTAssertEqual(Markdown.plainText("a < b"), "a < b")
    }

    // MARK: - Sent text/plain (Gmail's form)

    /// Links as Gmail writes them in the text part: `label <url>`, or the
    /// URL alone when the label is the URL.
    func testSentPlainTextWritesLinksAsGmailDoes() {
        XCTAssertEqual(Markdown.plainText("See [the docs](https://example.org/a_b_c) now"),
                       "See the docs <https://example.org/a_b_c> now")
        XCTAssertEqual(Markdown.plainText("[https://example.org](https://example.org)"),
                       "https://example.org")
        XCTAssertEqual(Markdown.plainText("[](https://example.org)"), "https://example.org")
        XCTAssertEqual(Markdown.plainText("[a@example.org](mailto:a@example.org)"), "a@example.org")
        XCTAssertEqual(Markdown.plainText("[Mail me](mailto:a@example.org)"),
                       "Mail me <mailto:a@example.org>")
        // An unsafe scheme is not a link in the HTML part either: as typed.
        XCTAssertEqual(Markdown.plainText("[x](javascript:alert(1))"), "[x](javascript:alert(1))")
    }

    /// A signature imported from Gmail (rich, with links), as the owner saw
    /// it in a decrypted message: no Markdown left in the text part.
    func testSentPlainTextOfALinkedSignature() {
        let body = "Ciao\n\n-- \n**Fabio**\n[Website](https://example.org) | [Blog](https://blog.example.org/x_y)"
        XCTAssertEqual(Markdown.plainText(body),
                       "Ciao\n\n-- \n*Fabio*\nWebsite <https://example.org> | Blog <https://blog.example.org/x_y>")
    }

    /// Bold and italic are `*text*`; the other markers go.
    func testSentPlainTextDropsOtherMarkers() {
        XCTAssertEqual(Markdown.plainText("**bold** __also__ *it* _it_ ~~gone~~"),
                       "*bold* *also* *it* *it* gone")
        XCTAssertEqual(Markdown.plainText("# Title\n## Sub"), "Title\nSub")
        XCTAssertEqual(Markdown.plainText("run `make_all` now"), "run make_all now")
        XCTAssertEqual(Markdown.plainText("```\nlet a_b_c = 1 **x**\n```\nafter"),
                       "let a_b_c = 1 **x**\nafter")
    }

    func testSentPlainTextBoldItalicAndParenthesesInURLs() {
        XCTAssertEqual(Markdown.plainText("***x*** here"), "*x* here")
        XCTAssertEqual(Markdown.plainText("[Foo](https://en.wikipedia.org/wiki/Foo_(bar))"),
                       "Foo <https://en.wikipedia.org/wiki/Foo_(bar)>")
        XCTAssertTrue(Markdown.toHTML("[Foo](https://e.org/Foo_(bar))")
            .contains("href=\"https://e.org/Foo_(bar)\""), "same rule in the HTML part")
    }

    /// A reply quotes the original as it is: only the authored text changes.
    func testSentPlainTextLeavesAReplyQuoteVerbatim() {
        let body = "See [docs](https://e.org)\n\nOn Mon, 1 Dec 2026 at 10:00, Ann <a@e.org> wrote:\n> run `make_all` and __x__\n> # not a heading"
        XCTAssertEqual(Markdown.sentPlainText(body),
                       "See docs <https://e.org>\n\nOn Mon, 1 Dec 2026 at 10:00, Ann <a@e.org> wrote:\n> run `make_all` and __x__\n> # not a heading")
    }

    /// A forwarded original likewise.
    func testSentPlainTextLeavesAForwardVerbatim() {
        let body = "**FYI**\n" + "\n" + ForwardComposer.marker + "\nFrom: Ann <a@e.org>\n\n[x](https://e.org) ```code```"
        let sent = Markdown.sentPlainText(body)
        XCTAssertTrue(sent.hasPrefix("*FYI*\n"), sent)
        XCTAssertTrue(sent.hasSuffix("\n\n[x](https://e.org) ```code```"), sent)
    }

    /// Compose's Plain text mode drops every marker, the emphasis stars too,
    /// keeps links readable and leaves a reply's quote as it is.
    func testPlainTextModeStripsAllFormatting() {
        let body = "# Hi\n**bold** *it* _it2_ ~~gone~~ <u>under</u> `code` [docs](https://e.org)\n\nOn Mon, 1 Dec 2026 at 10:00, Ann <a@e.org> wrote:\n> **kept**"
        XCTAssertEqual(Markdown.sentPlainText(body, emphasis: ""),
                       "Hi\nbold it it2 gone under code docs <https://e.org>\n\nOn Mon, 1 Dec 2026 at 10:00, Ann <a@e.org> wrote:\n> **kept**")
        // Already plain: nothing to convert, so no warning is needed.
        let plain = "Hi Ann,\n2 * 3 * 4 and snake_case"
        XCTAssertEqual(Markdown.sentPlainText(plain, emphasis: ""), plain)
    }

    /// What is not formatting stays as typed.
    func testSentPlainTextKeepsWhatIsNotFormatting() {
        let kept = "- one\n- two\n1. a\n> quoted\nsnake_case 2 * 3 * 4 $E=mc^2$ https://x.org/a_b_"
        XCTAssertEqual(Markdown.plainText(kept), kept)
        XCTAssertEqual(Markdown.plainText("-- \nRon"), "-- \nRon")
        XCTAssertEqual(Markdown.plainText("a\r\nb"), "a\nb")
    }

    func testIndentLeavesQuotesAndTheSignatureAlone() {
        let body = "hi\n> quoted\n\n-- \nRon"
        let r = Markdown.indentLines(body, selection: range(0, body.utf16.count), outdent: false)
        XCTAssertEqual(r.text, "  hi\n> quoted\n\n-- \nRon")
        let back = Markdown.indentLines(r.text, selection: range(0, r.text.utf16.count),
                                        outdent: true)
        XCTAssertEqual(back.text, body)
    }

    func testAnIndentedLineIsMarkdownSoTheHTMLKeepsIt() {
        XCTAssertTrue(Markdown.looksLikeMarkdown("one\n  two"))
        XCTAssertFalse(Markdown.looksLikeMarkdown("one\n two"))
    }
}
