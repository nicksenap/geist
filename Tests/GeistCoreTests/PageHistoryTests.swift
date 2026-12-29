import Testing

@testable import GeistCore

@Test func pagesAreRetracedLikeInABrowser() {
    var history = PageHistory("a")
    #expect(!history.canGoBack && !history.canGoForward)
    history.visit("a")
    #expect(!history.canGoBack)
    history.visit("b")
    history.visit("c")
    history.goBack()
    history.goBack()
    #expect(history.current == "a" && !history.canGoBack && history.canGoForward)
    history.goBack()
    #expect(history.current == "a")
    history.goForward()
    #expect(history.current == "b" && history.canGoForward)
    history.visit("d")
    #expect(history.current == "d" && !history.canGoForward)
    history.goBack()
    #expect(history.current == "b")
}
