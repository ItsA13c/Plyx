import Foundation

/// Selectable User-Agent profiles for GeForce NOW WebKit sessions.
public enum GFNBrowserProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case desktopChrome
    case desktopSafari
    case chromeOS
    case iOSStandalonePWA

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .desktopChrome: return "macOS Chrome"
        case .desktopSafari: return "macOS Safari"
        case .chromeOS: return "ChromeOS"
        case .iOSStandalonePWA: return "iOS PWA"
        }
    }

    public var userAgent: String {
        switch self {
        case .desktopChrome: return GFNUserScripts.desktopChromeUserAgent
        case .desktopSafari: return GFNUserScripts.desktopSafariUserAgent
        case .chromeOS: return GFNUserScripts.chromeOSUserAgent
        case .iOSStandalonePWA: return GFNUserScripts.iOSPWAUserAgent
        }
    }

    public var prefersDesktopContentMode: Bool {
        self != .iOSStandalonePWA
    }
}

/// Target virtual display resolution & aspect ratio presented to GeForce NOW's `ClientModeSelection`.
/// On stock iOS Safari, NVIDIA caps iPhones to 720p (`1376x640` / `1680x720`) at the phone's 2.16:1 aspect ratio.
/// Selecting an HD preset presents desktop macOS Safari capabilities and the chosen screen dimensions so GFN
/// unlocks 1080p / 1440p / 21:9 Ultrawide / 120 FPS streams while keeping the video fitted to the iPhone viewport.
public enum GFNDisplayPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case p1080
    case ultrawide1080
    case p1440
    case p1600
    case ultrawide1440
    case p4k
    case p5k
    case nativePhone

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .p1080: return "1080p 16:9"
        case .ultrawide1080: return "1080p 21:9"
        case .p1440: return "1440p 16:9"
        case .p1600: return "1600p 16:10"
        case .ultrawide1440: return "1440p 21:9"
        case .p4k: return "4K 16:9"
        case .p5k: return "5K 16:9"
        case .nativePhone: return "Native iPhone"
        }
    }

    public var virtualSize: (width: Int, height: Int)? {
        switch self {
        case .p1080: return (1920, 1080)
        case .ultrawide1080: return (2560, 1080)
        case .p1440: return (2560, 1440)
        case .p1600: return (2560, 1600)
        case .ultrawide1440: return (3440, 1440)
        case .p4k: return (3840, 2160)
        case .p5k: return (5120, 2880)
        case .nativePhone: return nil
        }
    }

    public var requiresDesktopSpoof: Bool {
        self != .nativePhone
    }
}

/// `WKUserScript` payloads and User-Agent constants injected into `play.geforcenow.com`.
public enum GFNUserScripts: Sendable {
    /// Safari iOS 18 mobile User-Agent compatible with GeForce NOW WebRTC on iOS.
    public static let iOSPWAUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    /// macOS Desktop Chrome User-Agent (avoids GFN's "partially supported on Safari" modal while unlocking all desktop resolutions).
    public static let desktopChromeUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"

    /// macOS Desktop Safari User-Agent (bypasses iOS "Add to Home Screen" check via desktop profile).
    public static let desktopSafariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Safari/605.1.15"

    /// ChromeOS User-Agent fallback for desktop-class web client layout testing.
    public static let chromeOSUserAgent =
        "Mozilla/5.0 (X11; CrOS x86_64 14541.0.0) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"

    /// Builds a `.atDocumentStart` shim that presents desktop macOS Chrome (or Safari) capabilities and the chosen
    /// virtual display resolution to GeForce NOW's `PlatformInfo` / `GetDeviceCapabilities` / `ClientModeSelection`,
    /// unlocking 1080p / 1440p / 1600p / 21:9 Ultrawide streams without GFN's Safari warning dialog.
    public static func displayOverrideJS(
        for preset: GFNDisplayPreset,
        profile: GFNBrowserProfile = .desktopChrome
    ) -> String? {
        guard let size = preset.virtualSize else { return nil }
        let w = size.width
        let h = size.height
        let spoofChrome = (profile != .desktopSafari)
        let browserIdentityJS: String
        if spoofChrome {
            browserIdentityJS = #"""
            // Present macOS Google Chrome 134 identity (passes GFN's ce() anti-forging check with
            // confidence 10 -> PlatformOS.MAC + PlatformBrowser.CHROME, eliminating the Safari warning popup).
            if (typeof Navigator !== 'undefined' && Navigator.prototype) {
                defineRO(Navigator.prototype, 'vendor', 'Google Inc.');
            }
            defineRO(window.navigator, 'vendor', 'Google Inc.');

            if (typeof window.chrome === 'undefined') {
                try {
                    Object.defineProperty(window, 'chrome', {
                        value: {
                            app: { isInstalled: false },
                            runtime: {}
                        },
                        configurable: true
                    });
                } catch (_) {
                    try { window.chrome = { runtime: {} }; } catch (_) {}
                }
            }

            (function() {
                var brands = [
                    { brand: 'Chromium', version: '134' },
                    { brand: 'Not:A-Brand', version: '24' },
                    { brand: 'Google Chrome', version: '134' }
                ];
                var fullVersionList = [
                    { brand: 'Chromium', version: '134.0.6998.89' },
                    { brand: 'Not:A-Brand', version: '24.0.0.0' },
                    { brand: 'Google Chrome', version: '134.0.6998.89' }
                ];
                var uaData = {
                    brands: brands,
                    mobile: false,
                    platform: 'macOS',
                    getHighEntropyValues: function() {
                        return Promise.resolve({
                            brands: brands,
                            fullVersionList: fullVersionList,
                            mobile: false,
                            model: '',
                            platform: 'macOS',
                            platformVersion: '15.3.0',
                            architecture: 'arm',
                            bitness: '64',
                            uaFullVersion: '134.0.6998.89',
                            formFactors: ['Desktop']
                        });
                    },
                    toJSON: function() {
                        return { brands: brands, mobile: false, platform: 'macOS' };
                    }
                };
                if (typeof Navigator !== 'undefined' && Navigator.prototype) {
                    defineRO(Navigator.prototype, 'userAgentData', uaData);
                }
                defineRO(window.navigator, 'userAgentData', uaData);
            })();
            """#
        } else {
            browserIdentityJS = #"""
            // GFN's PlatformInfo.sn() requires window.safari (or ApplePaySession.canMakePayments)
            // to classify macOS WebKit as PlatformBrowser.SAFARI with confidence 10.
            if (typeof window.safari === 'undefined') {
                try {
                    Object.defineProperty(window, 'safari', {
                        value: {
                            pushNotification: {
                                permission: function() { return { permission: 'default' }; }
                            }
                        },
                        configurable: true
                    });
                } catch (_) {
                    try { window.safari = { pushNotification: {} }; } catch (_) {}
                }
            }
            """#
        }
        return #"""
        (function() {
            'use strict';
            if (window.__plyxDisplayOverrideInstalled) return;
            window.__plyxDisplayOverrideInstalled = true;

            var TARGET_W = \#(w);
            var TARGET_H = \#(h);

            function defineRO(obj, prop, val) {
                try {
                    Object.defineProperty(obj, prop, {
                        get: function() { return val; },
                        configurable: true
                    });
                } catch (_) {}
            }

            // Override screen metrics read by GFN SystemInfo (LogicalResolution / PhysicalResolution)
            // and SDK GetDeviceCapabilities without altering CSS viewport (innerWidth/innerHeight).
            if (typeof Screen !== 'undefined' && Screen.prototype) {
                defineRO(Screen.prototype, 'width', TARGET_W);
                defineRO(Screen.prototype, 'height', TARGET_H);
                defineRO(Screen.prototype, 'availWidth', TARGET_W);
                defineRO(Screen.prototype, 'availHeight', TARGET_H);
            }
            if (window.screen) {
                defineRO(window.screen, 'width', TARGET_W);
                defineRO(window.screen, 'height', TARGET_H);
                defineRO(window.screen, 'availWidth', TARGET_W);
                defineRO(window.screen, 'availHeight', TARGET_H);
            }
            defineRO(window, 'devicePixelRatio', 1);

            // Prevent GFN's vendor.js fingerprinter from classifying desktop macOS UA as iOS/iPadOS.
            if (typeof Navigator !== 'undefined' && Navigator.prototype) {
                defineRO(Navigator.prototype, 'maxTouchPoints', 0);
                defineRO(Navigator.prototype, 'platform', 'MacIntel');
                defineRO(Navigator.prototype, 'standalone', undefined);
            }
            defineRO(window.navigator, 'maxTouchPoints', 0);
            defineRO(window.navigator, 'platform', 'MacIntel');
            defineRO(window.navigator, 'standalone', undefined);

            \#(browserIdentityJS)

            // GFN's PlatformInfo.ne() spawns an inline Blob Web Worker (`class Si { doWork() { return { platform: navigator.platform }; } }`)
            // to bypass main-thread overrides. WKUserScript does not inject into Blob Workers, so without
            // patching the worker Blob, iOS WebKit reports 'iPhone' -> NV-Device-OS: IOS -> 720p cap.
            if (typeof window.Blob === 'function') {
                var NativeBlob = window.Blob;
                var WORKER_PLATFORM_SHIM =
                    "(function(){var d={get:function(){return 'MacIntel';},configurable:true};" +
                    "try{if(typeof WorkerNavigator!=='undefined'&&WorkerNavigator.prototype)Object.defineProperty(WorkerNavigator.prototype,'platform',d);}catch(_){}" +
                    "try{if(typeof Navigator!=='undefined'&&Navigator.prototype)Object.defineProperty(Navigator.prototype,'platform',d);}catch(_){}" +
                    "try{if(typeof self!=='undefined'&&self.navigator)Object.defineProperty(self.navigator,'platform',d);}catch(_){}})();\n";

                var PatchedBlob = function(parts, options) {
                    if (Array.isArray(parts) && options && typeof options.type === 'string' && /javascript/i.test(options.type)) {
                        var hasPlatformCheck = false;
                        for (var i = 0; i < parts.length; i++) {
                            if (typeof parts[i] === 'string' && parts[i].indexOf('navigator.platform') !== -1) {
                                hasPlatformCheck = true;
                                break;
                            }
                        }
                        if (hasPlatformCheck) {
                            var rewritten = [WORKER_PLATFORM_SHIM];
                            for (var j = 0; j < parts.length; j++) {
                                var part = parts[j];
                                if (typeof part === 'string' && part.indexOf('navigator.platform') !== -1) {
                                    part = part.replace(/navigator\.platform/g, "'MacIntel'");
                                }
                                rewritten.push(part);
                            }
                            return new NativeBlob(rewritten, options);
                        }
                    }
                    return new NativeBlob(parts, options);
                };
                PatchedBlob.prototype = NativeBlob.prototype;
                try { Object.setPrototypeOf(PatchedBlob, NativeBlob); } catch (_) {}
                window.Blob = PatchedBlob;
            }

            if (typeof window.matchMedia === 'function') {
                var prevMatchMedia = window.matchMedia.bind(window);
                window.matchMedia = function(query) {
                    if (typeof query === 'string') {
                        // Normalize whitespace so both "(pointer: coarse)" and GFN's spaceless "(pointer:coarse)" / "(any-pointer:coarse)" match.
                        var q = query.toLowerCase().replace(/\s+/g, '');
                        var forced = null;
                        if (q.indexOf('hover:hover') !== -1 || q.indexOf('pointer:fine') !== -1 || q.indexOf('any-pointer:fine') !== -1) {
                            forced = true;
                        } else if (q.indexOf('hover:none') !== -1 || q.indexOf('pointer:coarse') !== -1 || q.indexOf('any-pointer:coarse') !== -1) {
                            forced = false;
                        }
                        if (forced !== null) {
                            return {
                                matches: forced,
                                media: query,
                                onchange: null,
                                addListener: function() {},
                                removeListener: function() {},
                                addEventListener: function() {},
                                removeEventListener: function() {},
                                dispatchEvent: function() { return false; }
                            };
                        }
                    }
                    return prevMatchMedia(query);
                };
            }
        })();
        """#
    }

    /// Injects or removes a stylesheet forcing the stream `<video>` element to `object-fit: cover`
    /// so `21:9` streams fill the iPhone display edge-to-edge with zero black bars (~8% horizontal crop).
    public static func fillScreenJS(enabled: Bool) -> String {
        let flag = enabled ? "true" : "false"
        return #"""
        (function() {
            'use strict';
            function applyFill(on) {
                var id = 'plyx-gfn-fill-screen';
                var existing = document.getElementById(id);
                if (!on) {
                    if (existing && existing.parentNode) existing.parentNode.removeChild(existing);
                    return;
                }
                if (existing) return;
                var style = document.createElement('style');
                style.id = id;
                style.textContent = 'video { object-fit: cover !important; width: 100vw !important; height: 100vh !important; max-width: none !important; max-height: none !important; }';
                (document.head || document.documentElement).appendChild(style);
            }
            window.__plyxSetFillScreen = applyFill;
            if (document.head || document.documentElement) {
                applyFill(\#(flag));
            } else {
                document.addEventListener('DOMContentLoaded', function() { applyFill(\#(flag)); }, { once: true });
            }
        })();
        """#
    }

    /// Emulates iOS Home Screen standalone PWA mode (`navigator.standalone === true` and
    /// `matchMedia('(display-mode: standalone)').matches === true`) so `play.geforcenow.com`
    /// enters the streaming UI instead of showing the "Add to Home Screen" prompt.
    public static let standalonePWAShimJS = #"""
    (function() {
        'use strict';
        if (window.__plyxStandaloneShimInstalled) return;
        window.__plyxStandaloneShimInstalled = true;

        function shouldReportStandalone() {
            // NVIDIA's /mall/index.html <head> inline script wipes window.location.hash = ''
            // whenever window.navigator.standalone is true during initial HTML parsing.
            // Return false only while document.readyState === 'loading' on a deeplink/streamer hash
            // so the route survives to Angular (all module bundles execute at 'interactive' or later).
            if (document.readyState === 'loading'
                && window.location.hash
                && (window.location.hash.indexOf('deeplink') !== -1 || window.location.hash.indexOf('streamer') !== -1)) {
                return false;
            }
            return true;
        }

        try {
            Object.defineProperty(Navigator.prototype, 'standalone', {
                get: shouldReportStandalone,
                configurable: true
            });
        } catch (_) {}

        try {
            Object.defineProperty(window.navigator, 'standalone', {
                get: shouldReportStandalone,
                configurable: true
            });
        } catch (_) {}

        if (typeof window.matchMedia === 'function') {
            var origMatchMedia = window.matchMedia.bind(window);
            window.matchMedia = function(query) {
                var mql = origMatchMedia(query);
                if (typeof query === 'string' && /display-mode\s*:\s*(standalone|fullscreen)/i.test(query)) {
                    return {
                        matches: true,
                        media: query,
                        onchange: null,
                        addListener: function() {},
                        removeListener: function() {},
                        addEventListener: function() {},
                        removeEventListener: function() {},
                        dispatchEvent: function() { return false; }
                    };
                }
                return mql;
            };
        }
    })();
    """#

    /// Overrides `navigator.getGamepads()` and `navigator.webkitGetGamepads()` at `.atDocumentStart`
    /// with a spec-compliant W3C standard Gamepad updated via `window.__plyxSetGamepadState`.
    /// Creates a fresh immutable snapshot (new Gamepad, axes array, buttons array, and timestamp)
    /// whenever any axis, trigger, or button changes so polling diff loops (like GeForce NOW)
    /// always detect continuous analog stick movement without latching.
    public static let gamepadBridgeJS = #"""
    (function() {
        'use strict';
        if (window.__plyxGamepadBridgeInstalled) return;
        window.__plyxGamepadBridgeInstalled = true;

        var GAMEPAD_ID = 'Xbox Wireless Controller (STANDARD GAMEPAD Vendor: 045e Product: 0b13)';
        var currentSnapshot = null;
        var wasConnected = false;

        var lastLx = 0.0, lastLy = 0.0, lastRx = 0.0, lastRy = 0.0;
        var lastLt = 0.0, lastRt = 0.0, lastMask = -1;

        function buildSnapshot(lx, ly, rx, ry, lt, rt, mask, connected, ts) {
            var btns = new Array(17);
            for (var i = 0; i < 17; i++) {
                var pressed = (mask & (1 << i)) !== 0;
                if (i === 6) {
                    var ltVal = lt < 0 ? 0 : (lt > 1 ? 1 : lt);
                    if (pressed && ltVal === 0) ltVal = 1.0;
                    var ltPressed = pressed || ltVal > 0.1;
                    btns[i] = Object.freeze({
                        pressed: ltPressed,
                        touched: ltPressed || ltVal > 0.01,
                        value: ltVal
                    });
                } else if (i === 7) {
                    var rtVal = rt < 0 ? 0 : (rt > 1 ? 1 : rt);
                    if (pressed && rtVal === 0) rtVal = 1.0;
                    var rtPressed = pressed || rtVal > 0.1;
                    btns[i] = Object.freeze({
                        pressed: rtPressed,
                        touched: rtPressed || rtVal > 0.01,
                        value: rtVal
                    });
                } else {
                    btns[i] = Object.freeze({
                        pressed: pressed,
                        touched: pressed,
                        value: pressed ? 1.0 : 0.0
                    });
                }
            }

            return Object.freeze({
                id: GAMEPAD_ID,
                index: 0,
                connected: connected,
                timestamp: ts,
                mapping: 'standard',
                axes: Object.freeze([lx, ly, rx, ry]),
                buttons: Object.freeze(btns),
                vibrationActuator: null,
                hapticActuators: Object.freeze([])
            });
        }

        function dispatchGamepadEvent(type, gp) {
            var ev;
            try {
                ev = new GamepadEvent(type, { gamepad: gp });
            } catch (e) {
                ev = new Event(type);
                try {
                    Object.defineProperty(ev, 'gamepad', { value: gp, enumerable: true });
                } catch (_) {}
            }
            window.dispatchEvent(ev);
        }

        function getVirtualGamepads() {
            return [wasConnected ? currentSnapshot : null, null, null, null];
        }

        try {
            Object.defineProperty(Navigator.prototype, 'getGamepads', {
                value: getVirtualGamepads,
                configurable: true,
                writable: true
            });
        } catch (e) {
            try { navigator.getGamepads = getVirtualGamepads; } catch (_) {}
        }

        if ('webkitGetGamepads' in Navigator.prototype || 'webkitGetGamepads' in navigator) {
            try {
                Object.defineProperty(Navigator.prototype, 'webkitGetGamepads', {
                    value: getVirtualGamepads,
                    configurable: true,
                    writable: true
                });
            } catch (e) {
                try { navigator.webkitGetGamepads = getVirtualGamepads; } catch (_) {}
            }
        }

        window.__plyxSetGamepadState = function(lx, ly, rx, ry, lt, rt, mask, connected) {
            var isConnected = !!connected;
            var changed = (isConnected !== wasConnected)
                || currentSnapshot === null
                || lx !== lastLx || ly !== lastLy
                || rx !== lastRx || ry !== lastRy
                || lt !== lastLt || rt !== lastRt
                || mask !== lastMask;

            if (!changed) return;

            lastLx = lx; lastLy = ly; lastRx = rx; lastRy = ry;
            lastLt = lt; lastRt = rt; lastMask = mask;

            var ts = (typeof performance !== 'undefined' && performance.now)
                ? performance.now()
                : Date.now();

            var prevConnected = wasConnected;
            wasConnected = isConnected;
            currentSnapshot = buildSnapshot(lx, ly, rx, ry, lt, rt, mask, isConnected, ts);

            if (isConnected !== prevConnected) {
                dispatchGamepadEvent(isConnected ? 'gamepadconnected' : 'gamepaddisconnected', currentSnapshot);
            }
        };
    })();
    """#

    /// Polyfills Pointer Lock APIs on iOS WebKit and defines `window.__plyxInjectMouseDelta(dx, dy)`.
    /// Pointer lock is disabled by default in controller mode (`__plyxAllowPointerLock === false`) so GFN's
    /// macOS desktop mouse handler (`Hs`) never locks the cursor or injects stray mouse/ESC events while
    /// playing with a gamepad. Switching Gyro Output Mode to `Mouse` enables pointer lock dynamically.
    public static let pointerLockBridgeJS = #"""
    (function() {
        'use strict';
        if (window.__plyxPointerLockBridgeInstalled) return;
        window.__plyxPointerLockBridgeInstalled = true;

        var lockedElement = null;
        window.__plyxAllowPointerLock = false;

        function firePointerLockChange() {
            var ev = new Event('pointerlockchange', { bubbles: true });
            document.dispatchEvent(ev);
        }

        function definePointerLockElement(target) {
            try {
                Object.defineProperty(target, 'pointerLockElement', {
                    get: function() { return lockedElement; },
                    configurable: true
                });
            } catch (_) {}
            try {
                Object.defineProperty(target, 'webkitPointerLockElement', {
                    get: function() { return lockedElement; },
                    configurable: true
                });
            } catch (_) {}
        }

        definePointerLockElement(Document.prototype);
        definePointerLockElement(document);

        var requestLock = function() {
            if (!window.__plyxAllowPointerLock) {
                var err;
                try {
                    err = new DOMException('Pointer lock disabled in controller mode', 'NotAllowedError');
                } catch (_) {
                    err = new Error('Pointer lock disabled in controller mode');
                    err.name = 'NotAllowedError';
                }
                return Promise.reject(err);
            }
            var self = this;
            lockedElement = self;
            Promise.resolve().then(firePointerLockChange);
            return Promise.resolve();
        };

        try {
            Object.defineProperty(Element.prototype, 'requestPointerLock', {
                value: requestLock,
                configurable: true,
                writable: true
            });
            Object.defineProperty(Element.prototype, 'webkitRequestPointerLock', {
                value: requestLock,
                configurable: true,
                writable: true
            });
        } catch (_) {}

        var exitLock = function() {
            if (lockedElement !== null) {
                lockedElement = null;
                Promise.resolve().then(firePointerLockChange);
            }
        };

        try {
            Object.defineProperty(Document.prototype, 'exitPointerLock', {
                value: exitLock,
                configurable: true,
                writable: true
            });
            Object.defineProperty(Document.prototype, 'webkitExitPointerLock', {
                value: exitLock,
                configurable: true,
                writable: true
            });
        } catch (_) {
            document.exitPointerLock = exitLock;
        }

        window.__plyxSetPointerLockEnabled = function(enabled) {
            var allow = !!enabled;
            window.__plyxAllowPointerLock = allow;
            if (!allow && lockedElement !== null) {
                exitLock();
            }
            var styleId = 'plyx-gfn-hide-cursor';
            var existing = document.getElementById(styleId);
            if (allow) {
                if (existing && existing.parentNode) existing.parentNode.removeChild(existing);
            } else if (!existing && (document.head || document.documentElement)) {
                var style = document.createElement('style');
                style.id = styleId;
                style.textContent = '#remote-video, #remote-video + canvas { cursor: none !important; } #remote-video + canvas { opacity: 0 !important; visibility: hidden !important; pointer-events: none !important; }';
                (document.head || document.documentElement).appendChild(style);
            }
        };

        if (document.head || document.documentElement) {
            window.__plyxSetPointerLockEnabled(false);
        } else {
            document.addEventListener('DOMContentLoaded', function() {
                window.__plyxSetPointerLockEnabled(window.__plyxAllowPointerLock);
            }, { once: true });
        }

        window.__plyxInjectMouseDelta = function(dx, dy) {
            if (!window.__plyxAllowPointerLock) return;
            var target = document.pointerLockElement
                || document.getElementById('remote-video')
                || document.querySelector('video')
                || document.body
                || document.documentElement;
            if (!target) return;

            var ev = new MouseEvent('mousemove', {
                bubbles: true,
                cancelable: true,
                view: window,
                movementX: dx,
                movementY: dy,
                clientX: 0,
                clientY: 0
            });

            if (ev.movementX !== dx) {
                try {
                    Object.defineProperty(ev, 'movementX', { value: dx, enumerable: true });
                } catch (_) {}
            }
            if (ev.movementY !== dy) {
                try {
                    Object.defineProperty(ev, 'movementY', { value: dy, enumerable: true });
                } catch (_) {}
            }
            try { ev.__plyxSynthetic = true; } catch (_) {}

            target.dispatchEvent(ev);
        };
    })();
    """#

    /// Isolates GFN's active video stream (`/streamer` / `#remote-video`) from stray mouse, hover, wheel,
    /// and controller-synthesized keyboard events caused by running macOS Desktop Safari mode on iOS WebKit.
    /// Deliberate finger taps on `#remote-video` remain allowed so Windows/Steam dialogs stay clickable,
    /// while continuous controller play stays 100% pure gamepad input without popping up the mouse cursor.
    public static let controllerInputIsolationJS = #"""
    (function() {
        'use strict';
        if (window.__plyxInputIsolationInstalled) return;
        window.__plyxInputIsolationInstalled = true;

        var lastTouchTs = 0;
        window.__plyxAllowHardwareKeyboard = false;

        function isStreamerActive() {
            if (document.getElementById('remote-video')) return true;
            var loc = (window.location.hash || '') + (window.location.pathname || '');
            if (loc.indexOf('streamer') !== -1) return true;
            // GFN periodically renames its stream element; any live WebRTC <video> means we're streaming.
            var vids = document.getElementsByTagName('video');
            for (var v = 0; v < vids.length; v++) {
                if (vids[v].srcObject) return true;
            }
            return false;
        }

        function isTouchDerived(ev) {
            return ev.pointerType === 'touch' || ev.pointerType === 'pen' || (Date.now() - lastTouchTs) < 450;
        }

        function isVisibleTextInput(el) {
            if (!el || el.nodeType !== 1) return false;
            if (el.id === 'hiddentext') return false;
            var tag = (el.tagName || '').toUpperCase();
            if (tag === 'INPUT' || tag === 'TEXTAREA' || el.isContentEditable) {
                var rect = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
                return !!(rect && rect.width > 1 && rect.height > 1);
            }
            return false;
        }

        function markTouch() {
            lastTouchTs = Date.now();
        }

        window.addEventListener('touchstart', markTouch, true);
        window.addEventListener('touchend', markTouch, true);

        // Block stray mousemove/pointermove/hover/wheel events from reaching GFN's desktop Hs handler
        // unless injected by Plyx's Gyro-to-Mouse mode (__plyxSynthetic === true).
        // WebKit also dispatches "fake" mousemove/hover events after layout and scroll changes, which GFN forwards
        // to the remote PC as mouse activity, so every hover/leave variant must be covered.
        var moveEvents = ['mousemove', 'pointermove', 'pointerrawupdate', 'mouseover', 'mouseenter',
                          'mouseout', 'mouseleave', 'pointerover', 'pointerenter', 'pointerout', 'pointerleave', 'wheel'];
        for (var i = 0; i < moveEvents.length; i++) {
            window.addEventListener(moveEvents[i], function(ev) {
                if (!ev || ev.__plyxSynthetic) return;
                if (!isStreamerActive()) return;
                ev.stopImmediatePropagation();
                if (ev.type === 'wheel' && ev.cancelable) {
                    ev.preventDefault();
                }
            }, true);
        }

        // Block phantom non-touch mouse button events on #remote-video so the remote Windows PC
        // doesn't switch to mouse/keyboard mode while playing with a controller.
        var clickEvents = ['mousedown', 'mouseup', 'pointerdown', 'pointerup', 'click', 'auxclick', 'contextmenu'];
        for (var j = 0; j < clickEvents.length; j++) {
            window.addEventListener(clickEvents[j], function(ev) {
                if (!ev || ev.__plyxSynthetic) return;
                if (!isStreamerActive()) return;
                if (!isTouchDerived(ev)) {
                    ev.stopImmediatePropagation();
                    if (ev.cancelable) ev.preventDefault();
                }
            }, true);
        }

        // Block iOS WKWebView / UIFocusSystem controller-synthesized key events during active streaming
        // unless a physical hardware keyboard is connected or the user is typing in a visible text field.
        var keyEvents = ['keydown', 'keyup', 'keypress'];
        for (var k = 0; k < keyEvents.length; k++) {
            window.addEventListener(keyEvents[k], function(ev) {
                if (!ev || ev.__plyxSynthetic) return;
                if (!isStreamerActive()) return;
                if (window.__plyxAllowHardwareKeyboard) return;
                if (isVisibleTextInput(ev.target) || isVisibleTextInput(document.activeElement)) return;
                ev.stopImmediatePropagation();
                if (ev.cancelable) ev.preventDefault();
            }, true);
        }
    })();
    """#

    /// Last-line-of-defense filter on GFN's WebRTC input data channels. GFN's web client generates mouse
    /// packets internally (absolute cursor sync when pointer lock is unavailable, hover sync, etc.) that never
    /// pass through DOM events, so DOM-level isolation alone can't stop them. In controller mode
    /// (`__plyxAllowPointerLock === false`) this unwraps GFN's v3 framing (`0x23` timestamp, `0x26` seq,
    /// `0x21` length-prefixed batches, `0x22` single packets) and drops outgoing mouse packets (abs=5,
    /// rel=7, btn down=8, btn up=9, wheel=10) while preserving gamepad/keyboard/heartbeat/control packets.
    public static let inputChannelFilterJS = #"""
    (function() {
        'use strict';
        if (window.__plyxInputChannelFilterInstalled) return;
        window.__plyxInputChannelFilterInstalled = true;
        if (typeof RTCDataChannel === 'undefined' || !RTCDataChannel.prototype) return;

        var MOUSE_TYPES = { 5: 1, 7: 1, 8: 1, 9: 1, 10: 1 };
        var stats = { dropped: 0, passed: 0 };
        window.__plyxInputChannelStats = stats;

        function toBytes(data) {
            try {
                if (data instanceof ArrayBuffer) return new Uint8Array(data);
                if (ArrayBuffer.isView(data)) return new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
            } catch (_) {}
            return null;
        }

        function u32le(b, o) {
            return (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)) >>> 0;
        }

        function isFramingStart(byte) {
            return byte === 0x21 || byte === 0x22 || byte === 0x26;
        }

        // Unwraps GFN v3 input framing: optional 0x23+8B timestamp, optional 0x26+3B seq,
        // then either 0x22+<payload>, one or more 0x21+<u16be len>+<payload>, or raw payload.
        function parsePacket(b) {
            if (!b || b.length < 4) return null;
            var o = 0;
            if (b[o] === 0x23 && o + 9 < b.length && isFramingStart(b[o + 9])) {
                o += 9;
            }
            if (b[o] === 0x26 && o + 4 < b.length && (b[o + 4] === 0x21 || b[o + 4] === 0x22)) {
                o += 4;
            }
            var prefixEnd = o;
            var subs = [];

            if (o < b.length && b[o] === 0x22) {
                if (o + 5 > b.length) return null;
                subs.push({ start: o, payloadStart: o + 1, end: b.length, type: u32le(b, o + 1) });
                return { prefixEnd: prefixEnd, subs: subs };
            }

            if (o + 3 <= b.length && b[o] === 0x21) {
                while (o + 3 <= b.length && b[o] === 0x21) {
                    var len = (b[o + 1] << 8) | b[o + 2];
                    var end = o + 3 + len;
                    if (len < 4 || end > b.length) return null;
                    subs.push({ start: o, payloadStart: o + 3, end: end, type: u32le(b, o + 3) });
                    o = end;
                }
                if (o === b.length && subs.length > 0) {
                    return { prefixEnd: prefixEnd, subs: subs };
                }
                return null;
            }

            if (o + 4 <= b.length && b[o] < 0x20 && b[o + 1] === 0 && b[o + 2] === 0 && b[o + 3] === 0) {
                subs.push({ start: o, payloadStart: o, end: b.length, type: u32le(b, o) });
                return { prefixEnd: prefixEnd, subs: subs };
            }

            return null;
        }

        function isGFNInputChannel(ch) {
            var label = (ch && ch.label) || '';
            return label.indexOf('input') !== -1;
        }

        function rebuildWithoutDropped(b, prefixEnd, kept) {
            var total = prefixEnd;
            for (var i = 0; i < kept.length; i++) {
                total += (kept[i].end - kept[i].start);
            }
            var out = new Uint8Array(total);
            if (prefixEnd > 0) out.set(b.subarray(0, prefixEnd), 0);
            var pos = prefixEnd;
            for (var j = 0; j < kept.length; j++) {
                var slice = b.subarray(kept[j].start, kept[j].end);
                out.set(slice, pos);
                pos += slice.length;
            }
            return out;
        }

        var nativeSend = RTCDataChannel.prototype.send;
        RTCDataChannel.prototype.send = function(data) {
            if (!window.__plyxAllowPointerLock && isGFNInputChannel(this)) {
                var bytes = toBytes(data);
                var parsed = parsePacket(bytes);
                if (!parsed) {
                    stats.passed++;
                    return nativeSend.apply(this, arguments);
                }

                var kept = [];
                var droppedAny = false;
                for (var i = 0; i < parsed.subs.length; i++) {
                    var sub = parsed.subs[i];
                    if (MOUSE_TYPES[sub.type]) {
                        stats.dropped++;
                        droppedAny = true;
                    } else {
                        kept.push(sub);
                    }
                }

                if (droppedAny) {
                    if (kept.length === 0) return;
                    var filtered = rebuildWithoutDropped(bytes, parsed.prefixEnd, kept);
                    stats.passed++;
                    return nativeSend.call(this, filtered);
                }
                stats.passed++;
            }
            return nativeSend.apply(this, arguments);
        };
    })();
    """#

    /// Monitors `RTCPeerConnection` `inbound-rtp` video telemetry (codec, resolution, decoded FPS, dropped frames,
    /// decoder implementation, and RTT) and optionally prioritizes hardware-accelerated H.264 / HEVC codecs.
    public static func webRTCMonitorJS(codecPreference: GFNVideoCodecPreference = .auto) -> String {
        let mode = codecPreference.rawValue
        return #"""
        (function() {
            'use strict';
            window.__plyxGFNCodecPreference = '\#(mode)';
            window.__plyxSetCodecPreference = function(nextMode) {
                window.__plyxGFNCodecPreference = nextMode || 'auto';
            };
            if (window.__plyxWebRTCMonitorInstalled) return;
            window.__plyxWebRTCMonitorInstalled = true;

            var NativePC = window.RTCPeerConnection || window.webkitRTCPeerConnection;
            if (!NativePC) return;

            var activePCs = [];
            var prevSamples = new WeakMap();

            function transformCodecs(codecs, mode) {
                if (!Array.isArray(codecs) || codecs.length === 0 || mode === 'auto') return codecs;
                var isVideo = codecs.some(function(c) {
                    return c && typeof c.mimeType === 'string' && c.mimeType.toLowerCase().indexOf('video/') === 0;
                });
                if (!isVideo) return codecs;

                var h264 = [];
                var hevc = [];
                var others = [];
                var aux = [];
                for (var i = 0; i < codecs.length; i++) {
                    var c = codecs[i];
                    var mime = (c && c.mimeType ? c.mimeType : '').toLowerCase();
                    if (mime === 'video/h264') {
                        h264.push(c);
                    } else if (mime === 'video/h265' || mime === 'video/hevc') {
                        hevc.push(c);
                    } else if (mime === 'video/rtx' || mime === 'video/red' || mime === 'video/ulpfec' || mime === 'video/flexfec') {
                        aux.push(c);
                    } else {
                        others.push(c);
                    }
                }

                if (mode === 'h264Only' && h264.length > 0) {
                    return h264.concat(aux);
                }
                if (h264.length === 0 && hevc.length === 0) {
                    return codecs;
                }
                return h264.concat(hevc, others, aux);
            }

            function reorderVideoSDP(sdp, mode) {
                if (!sdp || typeof sdp !== 'string' || mode === 'auto') return sdp;
                var lines = sdp.split('\r\n');
                var mIdx = -1;
                var endIdx = lines.length;
                for (var i = 0; i < lines.length; i++) {
                    if (lines[i].indexOf('m=video ') === 0) {
                        mIdx = i;
                        continue;
                    }
                    if (mIdx !== -1 && lines[i].indexOf('m=') === 0) {
                        endIdx = i;
                        break;
                    }
                }
                if (mIdx === -1) return sdp;

                var ptCodec = {};
                var rtxApt = {};
                for (var j = mIdx + 1; j < endIdx; j++) {
                    var line = lines[j];
                    if (line.indexOf('a=rtpmap:') === 0) {
                        var sp = line.indexOf(' ');
                        if (sp > 9) {
                            var pt = line.slice(9, sp);
                            var rest = line.slice(sp + 1).toLowerCase();
                            var slash = rest.indexOf('/');
                            ptCodec[pt] = slash !== -1 ? rest.slice(0, slash) : rest;
                        }
                    } else if (line.indexOf('a=fmtp:') === 0) {
                        var m = /^a=fmtp:(\d+)\s+.*\bapt=(\d+)/i.exec(line);
                        if (m) {
                            rtxApt[m[1]] = m[2];
                        }
                    }
                }

                var mParts = lines[mIdx].split(' ');
                if (mParts.length <= 4) return sdp;
                var header = mParts.slice(0, 3);
                var pts = mParts.slice(3);

                function codecKindForPT(pt) {
                    var c = ptCodec[pt] || '';
                    if (c === 'rtx' && rtxApt[pt]) {
                        c = ptCodec[rtxApt[pt]] || c;
                    }
                    return c;
                }

                var h264PTs = [];
                var hevcPTs = [];
                var otherPTs = [];
                for (var k = 0; k < pts.length; k++) {
                    var p = pts[k];
                    var kind = codecKindForPT(p);
                    if (kind === 'h264') h264PTs.push(p);
                    else if (kind === 'h265' || kind === 'hevc') hevcPTs.push(p);
                    else otherPTs.push(p);
                }

                if (h264PTs.length === 0 && hevcPTs.length === 0) return sdp;
                var ordered;
                if (mode === 'h264Only' && h264PTs.length > 0) {
                    ordered = h264PTs.concat(otherPTs.filter(function(p) {
                        var kind = codecKindForPT(p);
                        return kind === 'red' || kind === 'ulpfec' || kind === 'flexfec';
                    }));
                } else {
                    ordered = h264PTs.concat(hevcPTs, otherPTs);
                }
                lines[mIdx] = header.concat(ordered).join(' ');
                return lines.join('\r\n');
            }

            function applyTransceiverCodecPreference(pc) {
                var mode = window.__plyxGFNCodecPreference || 'auto';
                if (mode === 'auto' || !pc || typeof pc.getTransceivers !== 'function') return;
                if (typeof RTCRtpReceiver === 'undefined' || typeof RTCRtpReceiver.getCapabilities !== 'function') return;
                var caps = RTCRtpReceiver.getCapabilities('video');
                if (!caps || !Array.isArray(caps.codecs) || caps.codecs.length === 0) return;
                var preferred = transformCodecs(caps.codecs, mode);
                var transceivers = pc.getTransceivers() || [];
                for (var i = 0; i < transceivers.length; i++) {
                    var t = transceivers[i];
                    var kind = (t && t.receiver && t.receiver.track && t.receiver.track.kind)
                        || (t && t.sender && t.sender.track && t.sender.track.kind)
                        || '';
                    if (kind === 'video' && typeof t.setCodecPreferences === 'function') {
                        try { t.setCodecPreferences(preferred); } catch (_) {}
                    }
                }
            }

            if (typeof RTCRtpTransceiver !== 'undefined' && RTCRtpTransceiver.prototype && typeof RTCRtpTransceiver.prototype.setCodecPreferences === 'function') {
                var nativeSetCodecPrefs = RTCRtpTransceiver.prototype.setCodecPreferences;
                RTCRtpTransceiver.prototype.setCodecPreferences = function(codecs) {
                    var mode = window.__plyxGFNCodecPreference || 'auto';
                    if (mode !== 'auto') {
                        try {
                            var transformed = transformCodecs(codecs, mode);
                            return nativeSetCodecPrefs.call(this, transformed);
                        } catch (_) {}
                    }
                    return nativeSetCodecPrefs.apply(this, arguments);
                };
            }

            if (NativePC.prototype) {
                var nativeSetRemote = NativePC.prototype.setRemoteDescription;
                if (typeof nativeSetRemote === 'function') {
                    NativePC.prototype.setRemoteDescription = function(desc) {
                        var self = this;
                        var args = Array.prototype.slice.call(arguments);
                        if (args[0] && typeof args[0].sdp === 'string' && window.__plyxGFNCodecPreference !== 'auto') {
                            try {
                                args[0] = { type: args[0].type, sdp: reorderVideoSDP(args[0].sdp, window.__plyxGFNCodecPreference) };
                            } catch (_) {}
                        }
                        var p = nativeSetRemote.apply(self, args);
                        if (p && typeof p.then === 'function') {
                            return p.then(function(res) {
                                applyTransceiverCodecPreference(self);
                                return res;
                            });
                        }
                        return p;
                    };
                }

                var nativeCreateAnswer = NativePC.prototype.createAnswer;
                if (typeof nativeCreateAnswer === 'function') {
                    NativePC.prototype.createAnswer = function() {
                        var self = this;
                        applyTransceiverCodecPreference(self);
                        var p = nativeCreateAnswer.apply(self, arguments);
                        if (p && typeof p.then === 'function') {
                            return p.then(function(desc) {
                                var mode = window.__plyxGFNCodecPreference || 'auto';
                                if (desc && typeof desc.sdp === 'string' && mode !== 'auto') {
                                    try {
                                        return { type: desc.type, sdp: reorderVideoSDP(desc.sdp, mode) };
                                    } catch (_) {}
                                }
                                return desc;
                            });
                        }
                        return p;
                    };
                }
            }

            function registerPC(pc) {
                if (!pc || activePCs.indexOf(pc) !== -1) return pc;
                activePCs.push(pc);
                if (activePCs.length > 8) activePCs.shift();
                return pc;
            }

            var WrappedPC = function(config, constraints) {
                var pc = new NativePC(config, constraints);
                return registerPC(pc);
            };
            WrappedPC.prototype = NativePC.prototype;
            try { Object.setPrototypeOf(WrappedPC, NativePC); } catch (_) {}
            if (typeof NativePC.generateCertificate === 'function') {
                WrappedPC.generateCertificate = NativePC.generateCertificate.bind(NativePC);
            }
            window.RTCPeerConnection = WrappedPC;
            if (window.webkitRTCPeerConnection) {
                window.webkitRTCPeerConnection = WrappedPC;
            }

            function pollStats() {
                if (location.href.indexOf('play.geforcenow.com') === -1) return;
                activePCs = activePCs.filter(function(pc) {
                    return pc && pc.connectionState !== 'closed' && pc.signalingState !== 'closed';
                });
                if (activePCs.length === 0) return;

                var pc = activePCs[activePCs.length - 1];
                if (!pc || typeof pc.getStats !== 'function') return;

                pc.getStats().then(function(reportMap) {
                    var videoInbound = null;
                    var rttMs = 0;
                    var codecsById = {};

                    reportMap.forEach(function(stat) {
                        if (!stat) return;
                        if (stat.type === 'codec') {
                            codecsById[stat.id] = stat;
                        } else if (stat.type === 'inbound-rtp' && (stat.kind === 'video' || stat.mediaType === 'video')) {
                            if (!videoInbound || (stat.bytesReceived || 0) > (videoInbound.bytesReceived || 0)) {
                                videoInbound = stat;
                            }
                        } else if (stat.type === 'candidate-pair' && stat.state === 'succeeded' && (stat.nominated || rttMs === 0)) {
                            if (typeof stat.currentRoundTripTime === 'number') {
                                rttMs = Math.round(stat.currentRoundTripTime * 1000);
                            }
                        }
                    });

                    if (!videoInbound) return;

                    var now = (typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now();
                    var prev = prevSamples.get(pc);
                    var decoded = Number(videoInbound.framesDecoded || 0);
                    var fps = Number(videoInbound.framesPerSecond || 0);
                    if (fps <= 0 && prev && now > prev.ts && decoded >= prev.decoded) {
                        fps = ((decoded - prev.decoded) * 1000.0) / (now - prev.ts);
                    }
                    prevSamples.set(pc, { ts: now, decoded: decoded });

                    var codecMime = '';
                    if (videoInbound.codecId && codecsById[videoInbound.codecId]) {
                        codecMime = codecsById[videoInbound.codecId].mimeType || '';
                    }
                    var codecShort = codecMime.replace(/^video\//i, '').toUpperCase();

                    var dropped = Number(videoInbound.framesDropped || 0);
                    if (dropped === 0) {
                        var vids = document.getElementsByTagName('video');
                        for (var v = 0; v < vids.length; v++) {
                            if (vids[v].srcObject && typeof vids[v].getVideoPlaybackQuality === 'function') {
                                var q = vids[v].getVideoPlaybackQuality();
                                if (q && typeof q.droppedVideoFrames === 'number') {
                                    dropped = q.droppedVideoFrames;
                                    break;
                                }
                            }
                        }
                    }

                    var payload = {
                        fps: Math.round(fps * 10) / 10,
                        width: Number(videoInbound.frameWidth || 0),
                        height: Number(videoInbound.frameHeight || 0),
                        codec: codecShort,
                        decoderImpl: String(videoInbound.decoderImplementation || ''),
                        droppedFrames: dropped,
                        rttMs: rttMs
                    };
                    window.__plyxWebRTCStats = payload;

                    var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.plyxGFNStats;
                    if (h) h.postMessage(payload);
                }).catch(function() {});
            }

            setInterval(pollStats, 1500);
        })();
        """#
    }

    /// Passively observes GraphQL library responses via `window.fetch` and exposes `window.__plyxTryAutoClickPlay()`.
    public static let libraryObserverJS = #"""
    (function() {
        'use strict';
        if (window.__plyxLibraryObserverInstalled) return;
        window.__plyxLibraryObserverInstalled = true;

        function hasCatalogPayload(node, depth) {
            if (!node || typeof node !== 'object' || depth > 8) return false;
            if (Array.isArray(node)) {
                for (var i = 0; i < node.length; i++) {
                    if (hasCatalogPayload(node[i], depth + 1)) return true;
                }
                return false;
            }
            if (typeof node.title === 'string' && (node.id !== undefined || node.cmsId !== undefined)) {
                return true;
            }
            var keys = ['data', 'panels', 'sections', 'apps', 'items', 'games'];
            for (var k = 0; k < keys.length; k++) {
                var child = node[keys[k]];
                if (child && hasCatalogPayload(child, depth + 1)) return true;
            }
            return false;
        }

        function shouldInspectURL(url) {
            if (!url || typeof url !== 'string') return false;
            var lower = url.toLowerCase();
            return lower.indexOf('games.geforce.com/graphql') !== -1
                || lower.indexOf('/graphql') !== -1;
        }

        if (typeof window.fetch === 'function') {
            var origFetch = window.fetch;
            window.fetch = function(input, init) {
                var url = typeof input === 'string'
                    ? input
                    : (input && typeof input.url === 'string' ? input.url : '');
                var promise = origFetch.apply(this, arguments);

                if (shouldInspectURL(url)) {
                    promise.then(function(response) {
                        try {
                            if (!response || !response.ok) return;
                            var clone = response.clone();
                            clone.json().then(function(payload) {
                                if (!hasCatalogPayload(payload, 0)) return;
                                var handler = window.webkit
                                    && window.webkit.messageHandlers
                                    && window.webkit.messageHandlers.plyxGFNLibrary;
                                if (handler && typeof handler.postMessage === 'function') {
                                    handler.postMessage(payload);
                                }
                            }).catch(function() {});
                        } catch (_) {}
                    }).catch(function() {});
                }

                return promise;
            };
        }

        function findPlayButton() {
            // Priority 1: Exact Angular Material accent raised Play button from GFN's expanded game evidence panel
            var prioritySelectors = [
                'button[mat-raised-button][color="accent"][cdkfocusinitial="true"]',
                'button[mat-raised-button][color="accent"]',
                'button.mat-mdc-raised-button.mat-accent',
                '[data-testid*="play" i]',
                'button[aria-label*="play" i]',
                'button[aria-label*="resume" i]'
            ];

            for (var s = 0; s < prioritySelectors.length; s++) {
                var nodes = document.querySelectorAll(prioritySelectors[s]);
                for (var i = 0; i < nodes.length; i++) {
                    var el = nodes[i];
                    if (!el || el.disabled || el.getAttribute('aria-disabled') === 'true') continue;
                    var rect = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
                    if (!rect || rect.width <= 0 || rect.height <= 0) continue;
                    var labelEl = el.querySelector('.mat-mdc-button__label') || el;
                    var text = (labelEl.innerText || labelEl.textContent || '').trim().toLowerCase();
                    var aria = (el.getAttribute('aria-label') || '').trim().toLowerCase();
                    if (text === 'play' || text === 'resume' || text === 'continue'
                        || aria === 'play' || aria.indexOf('play ') === 0 || aria.indexOf('resume') === 0) {
                        return el;
                    }
                }
            }
            return null;
        }

        function dispatchRobustClick(el) {
            try { if (typeof el.focus === 'function') el.focus(); } catch (_) {}
            try { el.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, cancelable: true })); } catch (_) {}
            try { el.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true })); } catch (_) {}
            try { el.dispatchEvent(new MouseEvent('mouseup', { bubbles: true, cancelable: true })); } catch (_) {}
            try { el.click(); } catch (_) {}
        }

        window.__plyxTryAutoClickPlay = function() {
            if (window.location.hash && window.location.hash.indexOf('/streamer') !== -1) {
                return false;
            }
            var btn = findPlayButton();
            if (!btn) return false;
            dispatchRobustClick(btn);
            return true;
        };

        window.__plyxStartAutoClickPlay = function(timeoutMs) {
            if (window.__plyxAutoPlayStop) {
                try { window.__plyxAutoPlayStop(); } catch (_) {}
            }
            var maxWait = typeof timeoutMs === 'number' ? timeoutMs : 25000;
            var startedAt = Date.now();
            var lastClickAt = 0;
            var clickCount = 0;
            var done = false;
            var observer = null;
            var timer = null;

            function stop() {
                done = true;
                if (observer) { try { observer.disconnect(); } catch (_) {} observer = null; }
                if (timer) { clearInterval(timer); timer = null; }
            }
            window.__plyxAutoPlayStop = stop;

            function attempt() {
                if (done) return;
                if (window.location.hash && window.location.hash.indexOf('/streamer') !== -1) {
                    stop();
                    return;
                }
                var now = Date.now();
                if (now - startedAt > maxWait || clickCount >= 3) {
                    stop();
                    return;
                }
                if (now - lastClickAt < 1200) return;
                if (window.__plyxTryAutoClickPlay()) {
                    lastClickAt = now;
                    clickCount += 1;
                }
            }

            if (typeof MutationObserver !== 'undefined' && document.documentElement) {
                observer = new MutationObserver(attempt);
                observer.observe(document.documentElement, { childList: true, subtree: true, attributes: true });
            }
            timer = setInterval(attempt, 350);
            setTimeout(attempt, 450);
        };
    })();
    """#
}
