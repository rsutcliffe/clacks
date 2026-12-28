import CoreGraphics
import Testing
@testable import FastLink

@Test func aWindowIsMadeTheViewersSizeOrAsMuchOfItAsFits() {
    #expect(FittedWindow.size(viewer: (1180, 820), room: CGSize(width: 1920, height: 1055)) == CGSize(width: 1180, height: 820))
    #expect(FittedWindow.size(viewer: (1366, 1024), room: CGSize(width: 1280, height: 768)) == CGSize(width: 1024, height: 768))
}
