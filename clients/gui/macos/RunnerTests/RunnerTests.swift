import Cocoa
import CoreGraphics
import FlutterMacOS
import XCTest
@testable import SuperAgent

class RunnerTests: XCTestCase {

  func testResolveAndSynthesizeRejectNonLeftMouseDragEvents() throws {
    let cgScroll = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: nil,
        units: .pixel,
        wheelCount: 2,
        wheel1: 12,
        wheel2: 0,
        wheel3: 0
      )
    )
    let scrollEvent = try XCTUnwrap(NSEvent(cgEvent: cgScroll))
    XCTAssertEqual(scrollEvent.type, .scrollWheel)

    let keyEvent = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: 42,
        context: nil,
        characters: "a",
        charactersIgnoringModifiers: "a",
        isARepeat: false,
        keyCode: 0
      )
    )
    let appKitEvent = try XCTUnwrap(
      NSEvent.otherEvent(
        with: .appKitDefined,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: 42,
        context: nil,
        subtype: 0,
        data1: 0,
        data2: 0
      )
    )
    let mouseMovedEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .mouseMoved,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: 42,
        context: nil,
        eventNumber: 0,
        clickCount: 0,
        pressure: 0
      )
    )
    let leftMouseUpEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseUp,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: 42,
        context: nil,
        eventNumber: 5,
        clickCount: 1,
        pressure: 0
      )
    )

    let invalidEvents: [NSEvent] = [
      scrollEvent,
      keyEvent,
      appKitEvent,
      mouseMovedEvent,
      leftMouseUpEvent,
    ]

    for event in invalidEvents {
      XCTAssertNil(
        MainFlutterWindow.resolveLeftMouseDragEvent(
          lastLeftMouseEvent: nil,
          currentEvent: event,
          windowNumber: event.windowNumber
        )
      )
      XCTAssertNil(
        MainFlutterWindow.synthesizedLeftMouseUp(
          matching: event,
          location: .zero,
          windowNumber: event.windowNumber
        )
      )
    }
  }

  func testResolveAndSynthesizeAcceptMatchingWindowLeftMouseDownAndDrag() throws {
    let downEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown,
        location: NSPoint(x: 20, y: 30),
        modifierFlags: [.shift],
        timestamp: 100,
        windowNumber: 42,
        context: nil,
        eventNumber: 77,
        clickCount: 1,
        pressure: 1.0
      )
    )
    let dragEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDragged,
        location: NSPoint(x: 40, y: 35),
        modifierFlags: [],
        timestamp: 101,
        windowNumber: 42,
        context: nil,
        eventNumber: 78,
        clickCount: 1,
        pressure: 1.0
      )
    )
    let foreignDownEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown,
        location: .zero,
        modifierFlags: [],
        timestamp: 102,
        windowNumber: 99,
        context: nil,
        eventNumber: 88,
        clickCount: 1,
        pressure: 1.0
      )
    )

    XCTAssertEqual(
      MainFlutterWindow.resolveLeftMouseDragEvent(
        lastLeftMouseEvent: downEvent,
        currentEvent: dragEvent,
        windowNumber: 42
      ),
      downEvent
    )
    XCTAssertEqual(
      MainFlutterWindow.resolveLeftMouseDragEvent(
        lastLeftMouseEvent: nil,
        currentEvent: dragEvent,
        windowNumber: 42
      ),
      dragEvent
    )
    XCTAssertNil(
      MainFlutterWindow.resolveLeftMouseDragEvent(
        lastLeftMouseEvent: foreignDownEvent,
        currentEvent: nil,
        windowNumber: 42
      )
    )

    let upEvent = try XCTUnwrap(
      MainFlutterWindow.synthesizedLeftMouseUp(
        matching: downEvent,
        location: NSPoint(x: 10, y: 20),
        windowNumber: 42
      )
    )
    XCTAssertEqual(upEvent.type, .leftMouseUp)
    XCTAssertEqual(upEvent.eventNumber, 77)
    XCTAssertEqual(upEvent.windowNumber, 42)
    XCTAssertEqual(upEvent.locationInWindow, NSPoint(x: 10, y: 20))
  }

  func testAppDelegateBuffersAndDrainsSuperagentDeepLinks() throws {
    let delegate = AppDelegate()
    let ticketUrl = try XCTUnwrap(URL(string: "superagent://ticket/T-418"))
    let newUrl = try XCTUnwrap(
      URL(string: "superagent://new?project=superagent&branch=main&prompt=hello")
    )
    let ignoredUrl = try XCTUnwrap(URL(string: "https://example.com/ignored"))

    let handled = delegate.handleIncomingDeepLinkUrls(
      [ticketUrl, ignoredUrl, newUrl],
      activateApp: false
    )
    XCTAssertEqual(handled, [ticketUrl.absoluteString, newUrl.absoluteString])

    let drained = delegate.consumePendingDeepLinks()
    XCTAssertEqual(drained, [ticketUrl.absoluteString, newUrl.absoluteString])
    XCTAssertTrue(delegate.consumePendingDeepLinks().isEmpty)
  }

  func testAppDelegateCapsPendingDeepLinksQueue() throws {
    let delegate = AppDelegate()
    let total = AppDelegate.maxPendingDeepLinks + 10
    let urls = try (0..<total).map { idx in
      try XCTUnwrap(URL(string: "superagent://ticket/T-\(idx)"))
    }

    _ = delegate.handleIncomingDeepLinkUrls(urls, activateApp: false)
    let drained = delegate.consumePendingDeepLinks()
    XCTAssertEqual(drained.count, AppDelegate.maxPendingDeepLinks)
    XCTAssertEqual(drained.first, "superagent://ticket/T-10")
    XCTAssertEqual(drained.last, "superagent://ticket/T-\(total - 1)")
  }
}
