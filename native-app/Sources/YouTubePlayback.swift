import Foundation

// Installed for each watch document. The native 500 ms state poll drives all
// transitions so the layout, controls and ad handling use the same <video>.
enum YouTubePlayback {
    // Let the watch player load the correct segment from the outset. On a
    // retry we can also start clean, then seek once playback is established.
    static func watchURL(_ page: String, at seconds: Double) -> URL? {
        guard var url = URLComponents(string: page),
              let host = url.host?.lowercased(), host == "youtube.com" || host.hasSuffix(".youtube.com"),
              url.path == "/watch", var items = url.queryItems,
              items.contains(where: { $0.name == "v" && $0.value?.isEmpty == false }) else { return nil }
        items.removeAll { ["t", "start", "time_continue"].contains($0.name) }
        if url.fragment?.hasPrefix("t=") == true { url.fragment = nil }
        if seconds >= 5 && seconds.isFinite {
            items.append(URLQueryItem(name: "t", value: "\(Int(seconds))s"))
        }
        url.queryItems = items
        return url.url
    }

    static let script = #"""
    (() => {
        if (window.__floatYT || !/(^|\.)youtube\.com$/.test(location.hostname)) return;

        const style = document.createElement('style');
        style.textContent = `
            html, body { overflow: hidden !important; margin: 0 !important; background: black !important; }
            .ff-path {
                display: block !important; visibility: visible !important; opacity: 1 !important;
                transform: none !important; filter: none !important; overflow: visible !important;
                contain: none !important; clip-path: none !important; transition: none !important;
                max-width: none !important; max-height: none !important;
                width: 100% !important; height: 100% !important;
                padding: 0 !important; margin: 0 !important;
            }
            .ff-path:not(.ff-player) { position: static !important; z-index: auto !important; }
            .ff-player, video.ff-video, .ff-player .ytp-caption-window-container {
                position: fixed !important; inset: 0 !important;
                width: 100vw !important; height: 100vh !important;
                z-index: 2147483647 !important;
            }
            .ff-player { background: black !important; }
            video.ff-video {
                display: block !important; opacity: 1 !important; visibility: visible !important;
                object-fit: contain !important; transform: none !important;
                margin: 0 !important; background: black !important; z-index: 2147483646 !important;
            }
            .ff-player video:not(.ff-video) { opacity: 0 !important; pointer-events: none !important; }
            #masthead-container, #secondary, #below,
            .ff-player .ytp-chrome-top, .ff-player .ytp-chrome-bottom,
            .ff-player .ytp-gradient-top, .ff-player .ytp-gradient-bottom,
            .ff-player .ytp-ce-element, .ff-player .ytp-pause-overlay,
            .ff-player .ytp-cards-teaser { display: none !important; }
            .ff-player .ytp-caption-window-container {
                display: block !important; visibility: visible !important; opacity: 1 !important;
                pointer-events: none !important; background: transparent !important;
            }
            /* Keep YouTube's own visibility/countdown rules. Only raise the
               skip control and move it clear of the native hover bars. */
            .ff-skip-path { z-index: 2147483647 !important; }
            .ff-skip {
                position: fixed !important; top: 50% !important; bottom: auto !important;
                right: 12px !important; left: auto !important; transform: translateY(-50%) !important;
                z-index: 2147483647 !important; pointer-events: auto !important;
            }
        `;
        document.head.appendChild(style);

        const player = () => document.getElementById('movie_player') ||
            document.querySelector('.html5-video-player');
        const inAd = p => !!p && (p.classList.contains('ad-showing') ||
                                    p.classList.contains('ad-interrupting'));
        function hasSource(v) {
            if (!v || v.error || v.networkState === HTMLMediaElement.NETWORK_NO_SOURCE) return false;
            return v.readyState > 0 || !!v.srcObject || !!v.getAttribute('src') ||
                   !!v.querySelector('source[src]') ||
                   (v.networkState !== HTMLMediaElement.NETWORK_EMPTY && !!v.currentSrc);
        }

        function video(p = player()) {
            if (!p) return null;
            // Old ad/content nodes can stay connected. Avoid measuring the
            // area here, since our own fullscreen CSS would bias that choice.
            const candidates = Array.from(p.querySelectorAll('video'));
            const usable = candidates.filter(v => !v.ended && !v.hidden && hasSource(v));
            const main = usable.filter(v => v.matches('.html5-main-video'));
            const pool = !inAd(p) && main.length ? main : usable;
            return pool.find(v => !v.paused && v.readyState >= 2) ||
                   pool.find(v => !v.paused) || pool.find(v => v.readyState >= 2) ||
                   pool[0] || candidates[0] || null;
        }

        let path = [];
        function layout(p, v) {
            const next = [];
            for (let el = v.parentElement; el; el = el.parentElement) next.push(el);
            if (v.classList.contains('ff-video') && p.classList.contains('ff-player') &&
                next.length === path.length && next.every((el, i) =>
                    el === path[i] && el.classList.contains('ff-path'))) return;
            for (const el of path) el.classList.remove('ff-path', 'ff-player');
            document.querySelectorAll('.ff-video').forEach(el => el.classList.remove('ff-video'));
            path = next;
            for (const el of path) el.classList.add('ff-path');
            p.classList.add('ff-player');
            v.classList.add('ff-video');
            v.playsInline = true;
            v.controls = false;
        }

        const skipSelector = [
            '.ytp-ad-skip-button-modern', '.ytp-ad-skip-button', '.ytp-skip-ad-button',
            '.ytp-skip-ad button', '.ytp-ad-skip-button-slot button',
            '.ytp-ad-skip-button-container button'
        ].join(',');
        let lastAttempt = -Infinity;
        let skipPath = [];
        function clearSkip() {
            for (const el of skipPath) el.classList.remove('ff-skip', 'ff-skip-path');
            skipPath = [];
        }
        function skip(p, now) {
            if (now - lastAttempt < 1500) return null;
            clearSkip();
            for (const button of p.querySelectorAll(skipSelector)) {
                if (button.disabled || button.closest('[aria-disabled="true"],[hidden],[aria-hidden="true"]')) continue;
                const box = button.getBoundingClientRect();
                if (!box.width || !box.height || getComputedStyle(button).visibility !== 'visible') continue;
                let visible = true;
                for (let el = button; el && el !== p; el = el.parentElement) {
                    if (getComputedStyle(el).opacity === '0') visible = false;
                    skipPath.push(el);
                }
                if (!visible) { clearSkip(); continue; }
                for (const el of skipPath) el.classList.add(el === button ? 'ff-skip' : 'ff-skip-path');
                const r = button.getBoundingClientRect();
                const x = r.left + r.width / 2, y = r.top + r.height / 2;
                lastAttempt = now;
                // Only send a native click if it would actually hit Skip.
                // Retry while available, including after a long countdown.
                if (button.contains(document.elementFromPoint(x, y))) return {x, y};
                button.click();
                clearSkip();
                return null;
            }
            return null;
        }

        let active, source, wasAd = false, previousTime = 0;
        let stableSince = 0, lastPlay = -Infinity, resumeAt, lastContent;
        let lastSeek = -Infinity, seekAttempts = 0;
        let userTarget = null, lostSource = false;
        function seek(p, v, seconds) {
            // The player owns the streaming buffer. Use its seek API when
            // available, with a media-element fallback for other builds.
            try {
                if (typeof p.seekTo === 'function') {
                    p.seekTo(seconds, true);
                    return;
                }
            } catch (_) {}
            try { v.currentTime = seconds; } catch (_) {}
        }
        function play(p, v) {
            if (!hasSource(v) || v.seeking) return;
            try { p?.playVideo?.(); } catch (_) {}
            if (v.paused && !v.ended && !v.seeking && hasSource(v)) v.play().catch(() => {});
        }
        // WebKit also receives direct clicks and keyboard controls. Respect
        // these user pauses while still recovering from a player-driven pause.
        let userPlay = null;
        function observeGesture(event) {
            if (!event.isTrusted || !active) return;
            if (event.type === 'click' ? event.target !== active :
                !['Space', 'KeyK'].includes(event.code) || event.repeat) return;
            userPlay = active.paused;
        }
        document.addEventListener('click', observeGesture, true);
        document.addEventListener('keydown', observeGesture, true);

        function command(wantsPlay) {
            userPlay = null;
            const p = player(), v = video(p);
            if (v) layout(p, v);
            if (wantsPlay) {
                if (v?.ended && !inAd(p)) v.currentTime = 0;
                play(p, v);
            } else {
                try { p?.pauseVideo?.(); } catch (_) {}
                v?.pause();
            }
        }

        function userSeek(seconds) {
            const p = player(), v = video(p);
            if (!hasSource(v) || inAd(p) || !Number.isFinite(seconds)) return;
            userTarget = Math.max(0, Math.min(seconds, v.duration || seconds));
            resumeAt = userTarget;
            lastContent = null;
            lastSeek = performance.now();
            seekAttempts = 1;
            seek(p, v, userTarget);
        }

        function poll(startAt, wantsPlay) {
            const p = player(), v = video(p), ad = inAd(p), now = performance.now();
            if (resumeAt === undefined) resumeAt = startAt;
            if (!ad || !v) clearSkip();
            if (!v) {
                lostSource = true;
                return ad ? {status: 'ad-loading', ads: true, ready: false} : null;
            }
            const attached = hasSource(v);
            const gesture = userPlay;
            userPlay = null;
            if (gesture !== null) wantsPlay = gesture;
            const changed = active !== v || source !== v.currentSrc || ad !== wasAd ||
                (lostSource && attached);
            if (changed) {
                stableSince = now;
                lastPlay = lastAttempt = -Infinity;
                clearSkip();
                if (!ad && (wasAd || lostSource || active !== v)) {
                    if (lastContent != null) resumeAt = lastContent;
                    lastSeek = -Infinity;
                    seekAttempts = 0;
                }
                active = v;
                source = v.currentSrc;
                wasAd = ad;
            }
            lostSource = !attached;
            layout(p, v);
            const ready = attached && v.readyState >= 2 && v.videoWidth > 0;
            const progressing = ready && !changed && !v.seeking && !v.paused && v.currentTime > previousTime;
            previousTime = v.currentTime;
            // The same element can carry both streams. Wait out short gaps
            // between ads before seeking or saving a content checkpoint.
            let checkpoint = null;
            if (!ad && ready && !v.seeking && now - stableSince >= 1000) {
                const duration = v.duration;
                // Do not rewind a successful URL start or a normal ad return.
                // A rejected/ignored seek must not replace the saved position
                // with a timestamp from the beginning of the video.
                // An ad's short duration may still be visible after the
                // player drops its ad flag. Keep the target through that gap.
                if (resumeAt > 0 && (duration === Infinity ||
                    (v.currentTime >= resumeAt - 2 && v.currentTime <= resumeAt + 8) ||
                    (lastContent != null && v.currentTime >= resumeAt - 2))) {
                    resumeAt = 0;
                }
                if (resumeAt > 0 && duration > resumeAt && wantsPlay &&
                    now - lastSeek >= 3500 && seekAttempts < 3) {
                    // Avoid changing the stream while the player boots or is
                    // loading an ad. Some HTML5-only builds have no player API.
                    let canSeek = true;
                    try {
                        if (typeof p.getPlayerState === 'function') {
                            canSeek = progressing && p.getPlayerState() === 1;
                        }
                    } catch (_) { canSeek = false; }
                    if (canSeek) {
                        lastSeek = now;
                        seekAttempts++;
                        seek(p, v, resumeAt);
                    }
                } else if (!resumeAt && progressing && wantsPlay) {
                    userTarget = null;
                    checkpoint = lastContent = v.currentTime;
                }
            }
            const ended = !ad && v.ended && now - stableSince >= 1000 &&
                lastContent != null && Math.abs(v.duration - lastContent) <= 3;
            if (!wantsPlay) {
                if (!v.paused) command(false);
            } else if (attached && !v.seeking && !v.ended && v.paused && now - lastPlay >= 1500) {
                lastPlay = now;
                play(p, v);
            }
            const tc = ad && wantsPlay ? skip(p, now) : null;
            let status = ad ? (ready && !v.seeking ? 'ad' : 'ad-loading') :
                ended ? 'ended' : !attached ? 'missing-source' : v.seeking ? 'seeking' :
                !ready ? 'buffering' : resumeAt ? 'resuming' : v.paused ? 'paused' : 'playing';
            if (!ready && !ad) {
                try {
                    const code = p.getPlayerResponse?.()?.playabilityStatus?.status;
                    if (['LOGIN_REQUIRED', 'UNPLAYABLE', 'ERROR'].includes(code)) status = code;
                } catch (_) {}
            }
            return { status, userTarget, ct: v.currentTime, dur: isFinite(v.duration) ? v.duration : 0,
                     vol: v.volume, muted: v.muted, paused: v.paused, ready,
                     progressing: progressing && (ad || !resumeAt), checkpoint, ended,
                     ads: ad, tc, userPlay: gesture };
        }
        window.__floatYT = {
            video, poll, command, userSeek,
            get restoring() { return resumeAt === undefined || resumeAt > 0; }
        };
    })();
    """#
}
