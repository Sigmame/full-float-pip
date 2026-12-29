import XCTest
import WebKit
@testable import FloatVideo

final class PlaybackControlsTests: XCTestCase {
    @MainActor
    func testSkipButtonsAndCompactLayout() async throws {
        _ = NSApplication.shared
        let panel = FloatWindow(videoWidth: 460, videoHeight: 259, videoTitle: "Playback controls")
        defer { panel.close() }
        let content = try XCTUnwrap(panel.contentView)
        let buttons = content.subviews.flatMap { $0.subviews }.compactMap { $0 as? NSButton }
        let back = try XCTUnwrap(buttons.first { $0.action == #selector(FloatWindow.skipBackward) })
        let forward = try XCTUnwrap(buttons.first { $0.action == #selector(FloatWindow.skipForward) })
        XCTAssertNotNil(back.image)
        XCTAssertLessThan(back.frame.midX, forward.frame.midX)
        let bar = try XCTUnwrap(back.superview)
        for width: CGFloat in [320, 200, 280, 460] {
            panel.setContentSize(NSSize(width: width, height: width * 259 / 460))
            content.layoutSubtreeIfNeeded()
            let controls = bar.subviews.filter { $0 is NSControl && !$0.isHidden }
                .sorted { $0.frame.minX < $1.frame.minX }
            XCTAssertEqual(controls.compactMap { $0 as? NSButton }.count, 5)
            for (left, right) in zip(controls, controls.dropFirst()) {
                XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX, "Width: \(width)")
            }
            if width >= 320 {
                XCTAssertTrue(controls.contains { $0 is NSSlider })
                XCTAssertTrue(controls.contains { $0 is NSTextField })
            }
        }

        let view = try XCTUnwrap(content.subviews.compactMap { $0 as? WKWebView }.first)
        view.navigationDelegate = nil
        view.loadHTMLString("<video></video>", baseURL: nil)
        for _ in 0..<100 where view.isLoading { try await Task.sleep(nanoseconds: 30_000_000) }
        _ = try await view.evaluateJavaScript("""
            const v0 = document.querySelector('video');
            Object.defineProperty(v0, 'currentTime', { value: 17, writable: true });
            true
            """)
        for (button, expected) in [(back, 7), (back, 0), (forward, 10)] {
            button.performClick(nil)
            let actual = try await view.evaluateJavaScript("v0.currentTime")
            XCTAssertEqual(actual as? Int, expected)
        }
        _ = try await view.evaluateJavaScript("""
            v0.remove();
            window.position = 14;
            window.getPlayerState = () => ({ ct: window.position });
            window.playerCommand = (cmd, value) => { if (cmd === 'seek') window.position = value; };
            true
            """)
        for expected in [4, 0] {
            back.performClick(nil)
            let actual = try await view.evaluateJavaScript("window.position")
            XCTAssertEqual(actual as? Int, expected)
        }
    }

    @MainActor
    func testYouTubeBackUsesPlayerSeekAndIgnoresAds() async throws {
        _ = NSApplication.shared
        let panel = FloatWindow(videoWidth: 460, videoHeight: 259, videoTitle: "YouTube controls")
        defer { panel.closeWindow() }
        panel.loadVideo(url: "about:blank", videoSrc: nil, embedUrl: nil, currentTime: 0, site: "youtube")
        let view = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? WKWebView }.first)
        view.loadHTMLString("""
            <div id="movie_player"><video></video></div>
            <script>
            const p = document.getElementById('movie_player'), clip = p.querySelector('video');
            Object.defineProperties(clip, {
                currentTime: {value: 417.5, writable: true}, readyState: {value: 4},
                duration: {value: 600}, paused: {value: false}
            });
            p.seekTo = t => { window.lastSeek = t; clip.currentTime = t; };
            </script>
            """, baseURL: URL(string: "https://www.youtube.com/watch?v=test"))
        for _ in 0..<100 where view.isLoading { try await Task.sleep(nanoseconds: 30_000_000) }
        panel.skipBackward()
        let target = try await view.evaluateJavaScript("window.lastSeek")
        XCTAssertEqual(target as? Double, 407.5)
        _ = try await view.evaluateJavaScript("p.classList.add('ad-showing'); clip.currentTime = 15")
        panel.skipBackward()
        let adTime = try await view.evaluateJavaScript("clip.currentTime")
        XCTAssertEqual(adTime as? Int, 15)
    }
}
