import XCTest
import WebKit
@testable import FloatVideo

// Real WebKit layout and hit testing, with a deterministic media clock. No
// network requests or YouTube account required.
final class YouTubePlaybackTests: XCTestCase {
    @MainActor
    private func fixture() async throws -> WKWebView {
        _ = NSApplication.shared
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(
            source: YouTubePlayback.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 459, height: 259), configuration: config)
        view.loadHTMLString("""
            <!doctype html><html><head></head><body>
            <video id="preview"></video>
            <div id="movie_player">
                <div class="html5-video-container"></div>
                <div class="ytp-caption-window-container"></div>
                <div class="ytp-ad-module" style="position:absolute;bottom:0;right:0">
                    <button class="ytp-skip-ad-button" disabled>Skip</button>
                </div>
            </div>
            <script>
            const p = document.querySelector('#movie_player');
            const button = p.querySelector('button');
            let clock = 0;
            performance.now = () => clock;
            function media(time, main = true) {
                const v = document.createElement('video');
                v.className = main ? 'html5-main-video' : 'ad-video';
                for (const [key, value] of Object.entries({
                    paused: true, readyState: 4, videoWidth: 640, currentTime: time,
                    duration: main ? 600 : 30, ended: false
                })) Object.defineProperty(v, key, {value, writable: true});
                v.play = () => { v.paused = false; return Promise.resolve(); };
                v.pause = () => { v.paused = true; };
                p.querySelector('.html5-video-container').appendChild(v);
                return v;
            }
            const tick = (ms, play = true, start = 0) => {
                clock += ms;
                return window.__floatYT.poll(start, play);
            };
            </script></body></html>
            """, baseURL: URL(string: "https://www.youtube.com/watch?v=test"))
        for _ in 0..<100 {
            try await Task.sleep(nanoseconds: 30_000_000)
            if !view.isLoading { break }
        }
        return view
    }

    @MainActor
    func testCountdownAndHitTarget() async throws {
        let view = try await fixture()
        let ok = try await view.evaluateJavaScript("""
            (() => {
                const ad = media(0, false);
                p.classList.add('ad-showing');
                for (let i = 0; i < 30; ++i) {
                    ad.currentTime = i / 2;
                    if (tick(500, true, 120).tc || ad.currentTime !== i / 2) return false;
                }
                button.disabled = false;
                button.style.display = 'none';
                if (tick(500).tc) return false;
                button.style.display = '';
                ad.currentTime = 15;
                const hit = tick(500).tc;
                if (!hit || !button.contains(document.elementFromPoint(hit.x, hit.y))) return false;
                if (hit.y < 30 || hit.y > 210 || !tick(2000).tc) return false;
                p.classList.remove('ad-showing');
                return !tick(500).tc && !button.classList.contains('ff-skip') && ad.currentTime === 15;
            })()
            """)
        XCTAssertEqual(ok as? Bool, true)
    }

    @MainActor
    func testMidrollWithReplacementAndPause() async throws {
        let view = try await fixture()
        let ok = try await view.evaluateJavaScript("""
            (() => {
                if (tick(500) !== null) return false;
                const content = media(94);
                tick(500);
                content.currentTime = 95;
                if (tick(1000).checkpoint !== 95) return false;
                content.pause();
                p.classList.add('ad-interrupting');
                const ad = media(10, false);
                ad.play();
                if (tick(500).checkpoint !== null || !ad.matches('.ff-video')) return false;
                ad.pause();
                content.remove();
                p.classList.remove('ad-interrupting');
                const next = media(0);
                tick(500);
                tick(1000);
                if (next.paused || next.currentTime !== 95 || ad.currentTime !== 10) return false;
                if (window.__floatYT.video() !== next || ad.matches('.ff-video')) return false;
                const rect = next.getBoundingClientRect();
                if (rect.width !== innerWidth || rect.height !== innerHeight) return false;
                window.__floatYT.command(false);
                p.classList.add('ad-showing');
                tick(500, false);
                p.classList.remove('ad-showing');
                tick(500, false);
                tick(5000, false);
                return next.paused;
            })()
            """)
        XCTAssertEqual(ok as? Bool, true)
    }

    @MainActor
    func testPrerollReusingSameNodeAndDelayedReadiness() async throws {
        let view = try await fixture()
        let ok = try await view.evaluateJavaScript("""
            (() => {
                const v = media(0);
                v.readyState = 0;
                if (tick(500, true, 120).ready || tick(3000).progressing) return false;
                p.classList.add('ad-showing');
                v.readyState = 4;
                v.currentTime = 12;
                tick(500);
                tick(2000);
                if (v.currentTime !== 12) return false;
                p.classList.remove('ad-showing');
                v.pause();
                v.currentTime = 0;
                tick(500);
                tick(1000);
                if (v.paused || v.currentTime !== 120) return false;
                v.currentTime = 125;
                return tick(500).checkpoint === 125 && !tick(1000).progressing;
            })()
            """)
        XCTAssertEqual(ok as? Bool, true)
    }

    @MainActor
    func testNativeSkipClickAndResume() async throws {
        _ = NSApplication.shared
        let panel = FloatWindow(videoWidth: 459, videoHeight: 259, videoTitle: "Offline test")
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        defer { panel.closeWindow() }
        panel.loadVideo(url: "about:blank", videoSrc: nil, embedUrl: nil, currentTime: 0, site: "youtube")
        let view = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? WKWebView }.first)
        view.loadHTMLString("""
            <!doctype html><html><body>
            <div id="movie_player" class="ad-showing">
                <video class="html5-main-video"></video>
                <div class="ytp-ad-module" style="position:absolute;bottom:0;right:0">
                    <button class="ytp-ad-skip-button-modern">Skip</button>
                </div>
            </div>
            <script>
            const v = document.querySelector('video');
            Object.defineProperties(v, {
                readyState: {value: 4}, videoWidth: {value: 640}, paused: {value: false, writable: true}
            });
            v.play = () => { v.paused = false; return Promise.resolve(); };
            document.querySelector('button').onclick = event => {
                window.trusted = event.isTrusted;
                v.paused = true;
                document.querySelector('#movie_player').classList.remove('ad-showing');
            };
            </script></body></html>
            """, baseURL: URL(string: "https://www.youtube.com/watch?v=test"))
        for _ in 0..<50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if try await view.evaluateJavaScript("!!window.trusted && !document.querySelector('video').paused") as? Bool == true {
                return
            }
        }
        XCTFail("Native click did not reach Skip or the content stayed paused")
    }

    func testTimestampReplacesOldStartWithoutDroppingPlaylist() throws {
        let page = "https://www.youtube.com/watch?v=test&start=90&t=4s&list=demo#t=11"
        let url = try XCTUnwrap(YouTubePlayback.watchURL(page, at: 152.734521))
        XCTAssertEqual(url.absoluteString, "https://www.youtube.com/watch?v=test&list=demo&t=152s")
        XCTAssertEqual(YouTubePlayback.watchURL(page, at: 0)?.query, "v=test&list=demo")
    }

    @MainActor
    func testTimestampAlreadyAppliedDoesNotSeekAgain() async throws {
        let view = try await fixture()
        let result = try await view.evaluateJavaScript("""
            (() => {
                const v = media(152);
                let calls = 0;
                p.seekTo = () => calls++;
                tick(500, true, 152.734521);
                v.currentTime = 153;
                const state = tick(1200);
                return calls === 0 && state.checkpoint === 153 && state.progressing;
            })()
            """)
        XCTAssertEqual(result as? Bool, true)
    }

    @MainActor
    func testIgnoredSeekRetainsTargetUntilConfirmed() async throws {
        let view = try await fixture()
        let result = try await view.evaluateJavaScript("""
            (() => {
                const v = media(0);
                const attempts = [];
                p.getPlayerState = () => 3;
                p.seekTo = (seconds, allow) => {
                    attempts.push(seconds);
                    if (allow && attempts.length === 2) v.currentTime = seconds;
                };
                tick(500, true, 152.734521);
                tick(1500);
                if (attempts.length) return false;
                p.getPlayerState = () => 1;
                v.currentTime = 1;
                if (tick(500).checkpoint !== null || attempts.length !== 1 || !window.__floatYT.restoring) return false;
                v.currentTime = 2;
                if (tick(1000).checkpoint !== null || attempts.length !== 1) return false;
                v.currentTime = 5;
                if (tick(3000).checkpoint !== null || attempts.length !== 2) return false;
                v.currentTime += 0.5;
                return tick(500).checkpoint === 153.234521 && !window.__floatYT.restoring &&
                       attempts.every(t => t === 152.734521);
            })()
            """)
        XCTAssertEqual(result as? Bool, true)
    }

    @MainActor
    func testManualRetryAndUnavailableEmbedReturnToWatchPage() async throws {
        _ = NSApplication.shared
        var now: TimeInterval = 0
        let panel = FloatWindow(videoWidth: 459, videoHeight: 259, videoTitle: "Missing player",
                                playbackClock: { now })
        defer { panel.closeWindow() }
        let view = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? WKWebView }.first)
        let probe = FallbackProbe()
        probe.blockWatch = true
        view.navigationDelegate = probe
        panel.loadVideo(url: "https://www.youtube.com/watch?v=test", videoSrc: nil, embedUrl: nil,
                        currentTime: 152.734521, site: "youtube", httpServerPortProvider: { 12345 })
        now = 6
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertEqual(probe.url?.query, "v=test&t=152s")
        probe.url = nil
        panel.togglePlayPause()
        try await probe.waitForURL()
        XCTAssertEqual(probe.url?.path, "/watch")
        XCTAssertEqual(probe.url?.query, "v=test")
        probe.url = nil
        now = 27
        try await probe.waitForURL()
        XCTAssertEqual(probe.url?.path, "/play")
        XCTAssertTrue(probe.url?.query?.contains("t=152") == true)
        probe.url = nil
        _ = try await view.evaluateJavaScript("window.getPlayerState = () => ({embedError: 101}); true")
        try await probe.waitForURL()
        XCTAssertEqual(probe.url?.path, "/watch")
        probe.url = nil
        now = 50
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertNil(probe.url, "Must not return to an unavailable iframe")
    }

    @MainActor
    func testEmptyVideoIsNotPlayedAndReplacementWins() async throws {
        let view = try await fixture()
        let result = try await view.evaluateJavaScript("""
            (() => {
                const old = media(416);
                tick(500);
                old.currentTime = 417.398;
                if (tick(1000).checkpoint !== 417.398) return false;
                let calls = 0;
                p.playVideo = old.play = () => { calls++; return Promise.resolve(); };
                old.pause();
                old.readyState = 0;
                old.currentTime = 0;
                window.__floatYT.command(true);
                if (tick(500).status !== 'missing-source' || tick(2000).checkpoint || calls) return false;
                const replacement = media(0);
                replacement.classList.remove('html5-main-video');
                tick(500);
                tick(1000);
                return window.__floatYT.video() === replacement && replacement.currentTime === 417.398 &&
                       !replacement.paused && !old.matches('.ff-video');
            })()
            """)
        XCTAssertEqual(result as? Bool, true)
    }

    @MainActor
    func testReattachedStreamKeepsCheckpointThroughShortPlaceholder() async throws {
        let view = try await fixture()
        let result = try await view.evaluateJavaScript("""
            (() => {
                const v = media(416);
                tick(500);
                v.currentTime = 417.398;
                tick(1000);
                v.readyState = 0;
                v.currentTime = 0;
                tick(500);
                v.readyState = 4;
                v.duration = 30;
                tick(500);
                v.currentTime = 1;
                if (tick(1000).checkpoint != null) return false;
                v.duration = 600;
                v.currentTime = 2;
                tick(500);
                return v.currentTime === 417.398;
            })()
            """)
        XCTAssertEqual(result as? Bool, true)
    }

    @MainActor
    func testAdLoadingAndStuckSeekAreDistinct() async throws {
        let view = try await fixture()
        let result = try await view.evaluateJavaScript("""
            (() => {
                const v = media(416);
                Object.defineProperty(v, 'seeking', {value: false, writable: true});
                tick(500);
                v.currentTime = 417.398;
                tick(1000);
                p.classList.add('ad-showing');
                v.readyState = 0;
                if (tick(500).status !== 'ad-loading') return false;
                v.readyState = 4;
                v.currentTime = 15;
                if (tick(500).status !== 'ad') return false;
                p.classList.remove('ad-showing');
                let seeks = 0;
                p.seekTo = t => { seeks++; v.currentTime = t; v.seeking = true; };
                v.currentTime = 0;
                tick(500);
                tick(1000);
                v.readyState = 1;
                for (let i = 0; i < 18; ++i) {
                    const state = tick(500);
                    if (state.status !== 'seeking' || state.progressing || state.checkpoint != null) return false;
                }
                v.seeking = false;
                v.readyState = 4;
                v.currentTime += 0.5;
                return seeks === 1 && tick(500).checkpoint === 417.898;
            })()
            """)
        XCTAssertEqual(result as? Bool, true)
    }

    func testRecoveryDeadlinesAndPause() {
        var recovery = WatchRecovery()
        recovery.navigated(at: 0)
        recovery.observe(["status": "missing-source"], at: 1, wantsPlay: true)
        XCTAssertFalse(recovery.timedOut(at: 6), "An initial placeholder is not a detached stream")
        recovery.observe(["status": "playing", "checkpoint": 417.398, "ready": true, "progressing": true],
                         at: 7, wantsPlay: true)
        recovery.observe(["status": "missing-source"], at: 8, wantsPlay: true)
        XCTAssertFalse(recovery.timedOut(at: 11.9))
        XCTAssertTrue(recovery.timedOut(at: 12))
        recovery.observe(["status": "ad-loading"], at: 12, wantsPlay: true)
        XCTAssertFalse(recovery.timedOut(at: 18))
        recovery.observe(["status": "ad", "progressing": true], at: 19, wantsPlay: true)
        recovery.observe(["status": "seeking"], at: 20, wantsPlay: true)
        XCTAssertFalse(recovery.timedOut(at: 27.9))
        XCTAssertTrue(recovery.timedOut(at: 28))
        recovery.observe(["status": "seeking"], at: 40, wantsPlay: false)
        XCTAssertFalse(recovery.timedOut(at: 40))
        recovery.observe(["status": "buffering"], at: 41, wantsPlay: true)
        XCTAssertFalse(recovery.timedOut(at: 52))
        XCTAssertTrue(recovery.timedOut(at: 60))
    }

    func testOnlySustainedContentRestoresRetryBudget() {
        var recovery = WatchRecovery()
        recovery.navigated(at: 0, retry: true)
        recovery.observe(["status": "ad", "progressing": true], at: 1, wantsPlay: true)
        recovery.observe(["status": "ad", "progressing": true], at: 10, wantsPlay: true)
        XCTAssertEqual(recovery.retries, 1)
        XCTAssertFalse(recovery.playedContent)
        let sample: [String: Any] = ["status": "playing", "checkpoint": 417.398, "progressing": true]
        recovery.observe(sample, at: 12, wantsPlay: true)
        XCTAssertTrue(recovery.playedContent)
        XCTAssertEqual(recovery.retries, 1)
        recovery.observe(sample, at: 17, wantsPlay: true)
        XCTAssertEqual(recovery.retries, 0)
    }

    @MainActor
    func testDetachedStreamAndStuckSeekStayOnWatchPage() async throws {
        _ = NSApplication.shared
        var now: TimeInterval = 0
        let panel = FloatWindow(videoWidth: 459, videoHeight: 259, videoTitle: "Stall test",
                                playbackClock: { now })
        defer { panel.closeWindow() }
        let view = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? WKWebView }.first)
        let probe = FallbackProbe()
        probe.blockWatch = true
        view.navigationDelegate = probe
        panel.loadVideo(url: "https://www.youtube.com/watch?v=test", videoSrc: nil, embedUrl: nil,
                        currentTime: 366, site: "youtube", httpServerPortProvider: { 12345 })
        try await probe.waitForURL()
        XCTAssertEqual(probe.url?.query, "v=test&t=366s")
        probe.url = nil
        probe.blockWatch = false
        view.loadHTMLString("""
            <!doctype html><html><body>
            <div id="movie_player"><video></video></div>
            <script>
            let clock = 0;
            performance.now = () => clock;
            const v = document.querySelector('video');
            Object.defineProperties(v, {
                readyState: {value: 4, writable: true}, videoWidth: {value: 640}, paused: {value: false},
                currentTime: {value: 366, writable: true}, duration: {value: 500},
                seeking: {value: false, writable: true}
            });
            </script></body></html>
            """, baseURL: URL(string: "https://www.youtube.com/watch?v=test"))
        for _ in 0..<30 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if try await view.evaluateJavaScript("!!document.querySelector('.ff-video')") as? Bool == true {
                break
            }
        }
        probe.blockWatch = true
        _ = try await view.evaluateJavaScript("clock = 1500; v.currentTime = 367")
        try await Task.sleep(nanoseconds: 700_000_000)
        _ = try await view.evaluateJavaScript("clock = 52000; v.currentTime = 417.398")
        try await Task.sleep(nanoseconds: 700_000_000)
        _ = try await view.evaluateJavaScript("v.readyState = 0; v.currentTime = 0")
        now = 1
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertNil(probe.url)
        now = 5.5
        try await probe.waitForURL()
        XCTAssertEqual(probe.url?.path, "/watch")
        XCTAssertEqual(probe.url?.query, "v=test&t=417s")
        probe.url = nil
        // The probe cancels navigation. Simulate the replacement page
        // reaching the ad break, then getting stuck in a pending seek.
        _ = try await view.evaluateJavaScript("""
            document.querySelector('#movie_player').classList.add('ad-showing');
            v.readyState = 4; v.currentTime = 15;
            """)
        now = 6
        try await Task.sleep(nanoseconds: 700_000_000)
        _ = try await view.evaluateJavaScript("""
            document.querySelector('#movie_player').classList.remove('ad-showing');
            v.seeking = true; v.currentTime = 417.398;
            """)
        now = 7
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertNil(probe.url)
        now = 15.5
        try await probe.waitForURL()
        XCTAssertEqual(probe.url?.path, "/watch")
        XCTAssertEqual(probe.url?.query, "v=test")
        probe.url = nil
        now = 38
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertNil(probe.url, "No iframe or unbounded reload loop after successful content playback")
        panel.togglePlayPause()
        try await probe.waitForURL()
        XCTAssertEqual(probe.url?.query, "v=test&t=417s")
    }
}

@MainActor
private final class FallbackProbe: NSObject, WKNavigationDelegate {
    var url: URL?
    var blockWatch = false

    func waitForURL() async throws {
        for _ in 0..<25 where url == nil {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let target = navigationAction.request.url, target.host == "127.0.0.1" || blockWatch {
            url = target
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }
}
