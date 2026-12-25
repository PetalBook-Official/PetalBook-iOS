import Testing
import UIKit
import WebKit
@testable import PetalBook

@MainActor struct TopTapTests {
    private let web = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
    private let page = UIScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
    private let document = UIScrollView(frame: CGRect(x: 0, y: 100, width: 400, height: 700))

    init() {
        page.contentSize = CGSize(width: 400, height: 800)
        document.contentSize = CGSize(width: 400, height: 3000)
        web.addSubview(page)
        page.addSubview(document)
    }

    private var found: UIScrollView? { TopTap.box(in: web, page: page) }

    @Test func theDocumentsBox() { #expect(found === document) }

    @Test func aWideTableIsPassedOver() {
        let table = UIScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        table.contentSize = CGSize(width: 2000, height: 600)
        document.addSubview(table)
        #expect(found === document)
    }

    @Test func besideTheDividerOfTwoPanes() {
        document.frame.size.width = 192
        page.addSubview(UIView(frame: CGRect(x: 192, y: 100, width: 16, height: 700)))
        #expect(found === document)
        document.frame.origin.x = 208
        #expect(found === document)
    }

    @Test func aDialogOverItKeepsItWhereItIs() {
        page.addSubview(UIView(frame: page.bounds))
        #expect(found == nil)
    }

    @Test func thePageItselfIsTheSystems() {
        document.removeFromSuperview()
        page.contentSize.height = 3000
        #expect(found == nil)
    }

    @Test func oneTakesTheTapAtATime() {
        let web = WKWebView(), tap = TopTap()
        tap.contentOffset.y = 0
        tap.takes(true, for: web)
        #expect(tap.contentOffset.y > 0, "the system would not ask it")
        #expect(tap.scrollsToTop && !web.scrollView.scrollsToTop)
        tap.takes(false, for: web)
        #expect(!tap.scrollsToTop && web.scrollView.scrollsToTop)
        #expect(tap.scrollViewShouldScrollToTop(tap) == false)
    }
}
