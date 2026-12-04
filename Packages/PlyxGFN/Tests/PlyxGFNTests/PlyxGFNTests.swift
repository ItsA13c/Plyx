import XCTest
@testable import PlyxGFN
import PlyxInputEngine

final class PlyxGFNTests: XCTestCase {

    // MARK: - GFNButtonBitmask Tests

    func testW3CButtonBitmaskMappingForAll17Buttons() {
        let expectedIndices: [(GamepadButton, Int)] = [
            (.a, 0),
            (.b, 1),
            (.x, 2),
            (.y, 3),
            (.leftShoulder, 4),
            (.rightShoulder, 5),
            (.leftTriggerDigital, 6),
            (.rightTriggerDigital, 7),
            (.options, 8),
            (.menu, 9),
            (.leftThumbstickButton, 10),
            (.rightThumbstickButton, 11),
            (.dpadUp, 12),
            (.dpadDown, 13),
            (.dpadLeft, 14),
            (.dpadRight, 15),
            (.home, 16)
        ]

        var combinedMask: UInt32 = 0
        for (button, expectedBit) in expectedIndices {
            let singleMask = GFNButtonBitmask.bitmask(for: [button])
            XCTAssertEqual(singleMask, UInt32(1) << expectedBit, "Unexpected W3C bit index for \(button)")
            combinedMask |= singleMask
        }

        let allButtonsMask = GFNButtonBitmask.bitmask(for: Set(GamepadButton.allCases))
        XCTAssertEqual(allButtonsMask, combinedMask)
        XCTAssertEqual(allButtonsMask, (UInt32(1) << 17) - 1)
    }

    func testAnalogTriggersSetTriggerBitsWhenAboveThreshold() {
        let softMask = GFNButtonBitmask.bitmask(for: [], leftTrigger: 0.25, rightTrigger: 0.05)
        XCTAssertEqual(softMask, UInt32(1) << 6)

        let bothMask = GFNButtonBitmask.bitmask(for: [], leftTrigger: 0.5, rightTrigger: 0.9)
        XCTAssertEqual(bothMask, (UInt32(1) << 6) | (UInt32(1) << 7))
    }

    func testJSUpdateCallForRightStickDoesNotInjectMouseDelta() {
        var state = ProcessedInputState.neutral
        state.leftStick = Vec2(x: -0.5, y: 0.25)
        state.rightStick = Vec2(x: 0.75, y: -0.125)
        state.leftTrigger = 0.5
        state.rightTrigger = 1.0
        state.pressedButtons = [.a, .rightShoulder]
        state.mouseDelta = .zero

        let js = GFNButtonBitmask.jsUpdateCall(for: state, connected: true)
        let expectedMask = (UInt32(1) << 0) | (UInt32(1) << 5) | (UInt32(1) << 6) | (UInt32(1) << 7)
        // Y axes are negated for W3C Gamepad API convention (up = -1.0, down = +1.0)
        XCTAssertEqual(
            js,
            "window.__plyxSetGamepadState(-0.5,-0.25,0.75,0.125,0.5,1,\(expectedMask),true);"
        )
        XCTAssertFalse(js.contains("__plyxInjectMouseDelta"))
    }

    func testJSUpdateCallForRelativeMouseIncludesPointerLockDelta() {
        var state = ProcessedInputState.neutral
        state.rightStick = Vec2(x: 0.2, y: 0.0)
        state.mouseDelta = Vec2(x: 14.0, y: -6.0)

        let js = GFNButtonBitmask.jsUpdateCall(for: state, connected: true)
        XCTAssertTrue(js.hasPrefix("window.__plyxSetGamepadState(0,0,0.2,0,0,0,0,true);"))
        XCTAssertTrue(js.contains("window.__plyxInjectMouseDelta(14,-6);"))
    }

    // MARK: - GFNLaunchConfiguration Tests

    func testLaunchConfigurationDeepLinkURL() {
        let config = GFNLaunchConfiguration(
            gameId: "59013b48-11cb-4307-8ac1-a3480a89ecb7",
            autoClickPlay: true
        )
        XCTAssertEqual(
            config.deepLinkURL?.absoluteString,
            "https://play.geforcenow.com/mall/#/deeplink?action=play-game&game-id=59013b48-11cb-4307-8ac1-a3480a89ecb7"
        )
    }

    // MARK: - GFNCatalogClient Tests

    func testParsePublicCatalogJSONExtractsSteamAppIdAndDeduplicatesStorefronts() throws {
        let json = """
        [
          {
            "id": 1001,
            "title": "DOOM Eternal",
            "store": "Steam",
            "steamUrl": "https://store.steampowered.com/app/782330/DOOM_Eternal/"
          },
          {
            "id": 1002,
            "title": "DOOM Eternal",
            "store": "Xbox",
            "steamUrl": ""
          },
          {
            "id": "59013b48-11cb-4307-8ac1-a3480a89ecb7",
            "title": "DOOM Eternal",
            "store": "Epic",
            "steamUrl": ""
          },
          {
            "id": 2001,
            "title": "Cyberpunk 2077",
            "store": "GOG",
            "steamUrl": ""
          },
          {
            "id": 2002,
            "title": "Cyberpunk 2077",
            "store": "Steam",
            "steamUrl": "https://store.steampowered.com/app/1091500"
          }
        ]
        """

        let entries = try GFNCatalogClient.parsePublicCatalogJSON(Data(json.utf8))
        XCTAssertEqual(entries.count, 2)

        let doom = entries[0]
        XCTAssertEqual(doom.id, "59013b48-11cb-4307-8ac1-a3480a89ecb7")
        XCTAssertEqual(doom.title, "DOOM Eternal")
        XCTAssertEqual(doom.storefronts, ["Steam", "Xbox", "Epic"])
        XCTAssertEqual(doom.steamAppId, 782330)
        XCTAssertFalse(doom.isInUserLibrary)

        let cyberpunk = entries[1]
        XCTAssertEqual(cyberpunk.title, "Cyberpunk 2077")
        XCTAssertEqual(cyberpunk.storefronts, ["GOG", "Steam"])
        XCTAssertEqual(cyberpunk.steamAppId, 1091500)
    }

    func testParseLivePublicGraphQLGameListPayload() throws {
        let json = """
        {
          "data": {
            "apps": {
              "numberReturned": 2,
              "pageInfo": { "endCursor": "NzUw", "hasNextPage": true },
              "items": [
                {
                  "id": "e5bd86f0-3f67-4bec-a505-d1315f3c0d50",
                  "title": "Half-Life® 2",
                  "variants": [
                    { "id": "19111", "appStore": "STEAM", "storeId": "220" }
                  ]
                },
                {
                  "id": "59013b48-11cb-4307-8ac1-a3480a89ecb7",
                  "title": "DOOM Eternal",
                  "variants": [
                    { "id": "1001", "appStore": "STEAM", "storeId": "782330" },
                    { "id": "1002", "appStore": "XBOX", "storeId": "9P5S26314HWQ" }
                  ]
                }
              ]
            }
          }
        }
        """

        let page = try GFNCatalogClient.parsePublicGraphQLPage(Data(json.utf8))
        XCTAssertTrue(page.hasNextPage)
        XCTAssertEqual(page.endCursor, "NzUw")
        XCTAssertEqual(page.entries.count, 2)
        XCTAssertEqual(page.entries[0].id, "e5bd86f0-3f67-4bec-a505-d1315f3c0d50")
        XCTAssertEqual(page.entries[0].steamAppId, 220)
        XCTAssertEqual(page.entries[0].storefronts, ["Steam"])
        XCTAssertEqual(page.entries[1].steamAppId, 782330)
        XCTAssertEqual(page.entries[1].storefronts, ["Steam", "Xbox"])
    }

    func testParseGraphQLLibraryPayloadExtractsNestedPanelsAndItems() {
        let payload: [String: Any] = [
            "data": [
                "panels": [
                    [
                        "name": "MY_LIBRARY",
                        "sections": [
                            [
                                "items": [
                                    [
                                        "id": "a1234567-0000-4000-8000-000000000003",
                                        "title": "Cyberpunk 2077",
                                        "steamUrl": "https://store.steampowered.com/app/1091500/Cyberpunk_2077/",
                                        "images": [
                                            "HERO_IMAGE": "https://img.geforcenow.com/cp2077-hero.jpg"
                                        ],
                                        "variants": [
                                            ["appStore": "Steam"],
                                            ["appStore": "GOG"]
                                        ]
                                    ],
                                    [
                                        "cmsId": "cms-apex-005",
                                        "title": "Apex Legends",
                                        "variants": [
                                            ["appStore": "EA"],
                                            ["appStore": "Steam"]
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ],
                "apps": [
                    "items": [
                        [
                            "id": "59013b48-11cb-4307-8ac1-a3480a89ecb7",
                            "title": "DOOM Eternal",
                            "steamAppId": 782330,
                            "store": "Steam"
                        ]
                    ]
                ]
            ]
        ]

        let entries = GFNCatalogClient.parseGraphQLLibraryPayload(payload)
        XCTAssertEqual(entries.count, 3)

        let cp = entries.first { $0.title == "Cyberpunk 2077" }
        XCTAssertNotNil(cp)
        XCTAssertEqual(cp?.id, "a1234567-0000-4000-8000-000000000003")
        XCTAssertEqual(cp?.storefronts, ["Steam", "GOG"])
        XCTAssertEqual(cp?.steamAppId, 1091500)
        XCTAssertEqual(cp?.heroImageURL?.absoluteString, "https://img.geforcenow.com/cp2077-hero.jpg")
        XCTAssertEqual(cp?.isInUserLibrary, true)

        let apex = entries.first { $0.title == "Apex Legends" }
        XCTAssertEqual(apex?.id, "cms-apex-005")
        XCTAssertEqual(apex?.storefronts, ["EA", "Steam"])
        XCTAssertEqual(apex?.isInUserLibrary, true)

        let doom = entries.first { $0.title == "DOOM Eternal" }
        XCTAssertEqual(doom?.steamAppId, 782330)
        XCTAssertEqual(doom?.storefronts, ["Steam"])
    }

    func testCatalogSearchRelevanceRanking() {
        let entries = [
            GFNCatalogEntry(id: "1", title: "Subnautica: Below Zero"),
            GFNCatalogEntry(id: "2", title: "DOOM Eternal", isInUserLibrary: false),
            GFNCatalogEntry(id: "3", title: "DOOM", isInUserLibrary: true),
            GFNCatalogEntry(id: "4", title: "DOOM (2016)"),
            GFNCatalogEntry(id: "5", title: "Mighty DOOM"),
            GFNCatalogEntry(id: "6", title: "Undoomed")
        ]

        let results = GFNCatalogClient.search("doom", in: entries, limit: 10)
        XCTAssertEqual(
            results.map(\.title),
            ["DOOM", "DOOM (2016)", "DOOM Eternal", "Mighty DOOM", "Undoomed"]
        )

        let limited = GFNCatalogClient.search("doom", in: entries, limit: 2)
        XCTAssertEqual(limited.map(\.title), ["DOOM", "DOOM (2016)"])
    }

    // MARK: - GFNUserScripts Tests

    func testUserScriptsContainExpectedBridgesAndUserAgent() {
        XCTAssertTrue(GFNUserScripts.iOSPWAUserAgent.contains("iPhone"))
        XCTAssertTrue(GFNUserScripts.iOSPWAUserAgent.contains("Safari/"))

        XCTAssertFalse(GFNUserScripts.gamepadBridgeJS.isEmpty)
        XCTAssertTrue(GFNUserScripts.gamepadBridgeJS.contains("getGamepads"))
        XCTAssertTrue(GFNUserScripts.gamepadBridgeJS.contains("webkitGetGamepads"))
        XCTAssertTrue(GFNUserScripts.gamepadBridgeJS.contains("__plyxSetGamepadState"))
        XCTAssertTrue(GFNUserScripts.gamepadBridgeJS.contains("gamepadconnected"))

        XCTAssertFalse(GFNUserScripts.pointerLockBridgeJS.isEmpty)
        XCTAssertTrue(GFNUserScripts.pointerLockBridgeJS.contains("requestPointerLock"))
        XCTAssertTrue(GFNUserScripts.pointerLockBridgeJS.contains("exitPointerLock"))
        XCTAssertTrue(GFNUserScripts.pointerLockBridgeJS.contains("pointerLockElement"))
        XCTAssertTrue(GFNUserScripts.pointerLockBridgeJS.contains("pointerlockchange"))
        XCTAssertTrue(GFNUserScripts.pointerLockBridgeJS.contains("__plyxInjectMouseDelta"))
        XCTAssertTrue(GFNUserScripts.pointerLockBridgeJS.contains("__plyxAllowPointerLock"))
        XCTAssertTrue(GFNUserScripts.pointerLockBridgeJS.contains("__plyxSetPointerLockEnabled"))

        XCTAssertTrue(GFNUserScripts.controllerInputIsolationJS.contains("stopImmediatePropagation"))
        XCTAssertTrue(GFNUserScripts.controllerInputIsolationJS.contains("remote-video"))
        XCTAssertTrue(GFNUserScripts.controllerInputIsolationJS.contains("__plyxSynthetic"))
        XCTAssertTrue(GFNUserScripts.controllerInputIsolationJS.contains("pointerleave"))
        XCTAssertTrue(GFNUserScripts.controllerInputIsolationJS.contains("contextmenu"))
        XCTAssertTrue(GFNUserScripts.controllerInputIsolationJS.contains("srcObject"))

        XCTAssertTrue(GFNUserScripts.inputChannelFilterJS.contains("RTCDataChannel"))
        XCTAssertTrue(GFNUserScripts.inputChannelFilterJS.contains("parsePacket"))
        XCTAssertTrue(GFNUserScripts.inputChannelFilterJS.contains("MOUSE_TYPES"))
        XCTAssertTrue(GFNUserScripts.inputChannelFilterJS.contains("rebuildWithoutDropped"))

        XCTAssertFalse(GFNUserScripts.libraryObserverJS.isEmpty)
        XCTAssertTrue(GFNUserScripts.libraryObserverJS.contains("plyxGFNLibrary"))
        XCTAssertTrue(GFNUserScripts.libraryObserverJS.contains("games.geforce.com/graphql"))
        XCTAssertTrue(GFNUserScripts.libraryObserverJS.contains("__plyxTryAutoClickPlay"))
    }

    func testGFNLaunchDeepLinkUsesPlayGameActionForUUIDAndCmsId() {
        let uuidConfig = GFNLaunchConfiguration(gameId: "2641992d-b1ab-4491-9bf1-f7b446230aa7")
        XCTAssertEqual(
            uuidConfig.deepLinkURL?.absoluteString,
            "https://play.geforcenow.com/mall/#/deeplink?action=play-game&game-id=2641992d-b1ab-4491-9bf1-f7b446230aa7"
        )

        let cmsConfig = GFNLaunchConfiguration(gameId: "100851911")
        XCTAssertEqual(
            cmsConfig.deepLinkURL?.absoluteString,
            "https://play.geforcenow.com/mall/#/deeplink?action=play-game&cms-id=100851911"
        )

        XCTAssertTrue(GFNUserScripts.standalonePWAShimJS.contains("shouldReportStandalone"))
        XCTAssertTrue(GFNUserScripts.standalonePWAShimJS.contains("readyState === 'loading'"))
        XCTAssertTrue(GFNUserScripts.libraryObserverJS.contains("__plyxStartAutoClickPlay"))
        XCTAssertTrue(GFNUserScripts.libraryObserverJS.contains("mat-raised-button"))
        XCTAssertTrue(GFNUserScripts.libraryObserverJS.contains("mat-mdc-button__label"))

        XCTAssertNil(GFNUserScripts.displayOverrideJS(for: .nativePhone))
        let js1080Chrome = GFNUserScripts.displayOverrideJS(for: .p1080, profile: .desktopChrome) ?? ""
        XCTAssertTrue(js1080Chrome.contains("TARGET_W = 1920"))
        XCTAssertTrue(js1080Chrome.contains("TARGET_H = 1080"))
        XCTAssertTrue(js1080Chrome.contains("maxTouchPoints"))
        XCTAssertTrue(js1080Chrome.contains("MacIntel"))
        XCTAssertTrue(js1080Chrome.contains("WorkerNavigator"))
        XCTAssertTrue(js1080Chrome.contains("window.chrome"))
        XCTAssertTrue(js1080Chrome.contains("Google Chrome"))
        XCTAssertTrue(js1080Chrome.contains("userAgentData"))
        XCTAssertFalse(js1080Chrome.contains("window.safari"))
        XCTAssertTrue(js1080Chrome.contains("any-pointer:coarse"))
        XCTAssertTrue(js1080Chrome.contains("defineRO(window.navigator, 'standalone', undefined)"))

        let js1080Safari = GFNUserScripts.displayOverrideJS(for: .p1080, profile: .desktopSafari) ?? ""
        XCTAssertTrue(js1080Safari.contains("window.safari"))
        XCTAssertFalse(js1080Safari.contains("userAgentData"))
        XCTAssertTrue(GFNUserScripts.desktopChromeUserAgent.contains("Chrome/134"))

        let jsUW = GFNUserScripts.displayOverrideJS(for: .ultrawide1080) ?? ""
        XCTAssertTrue(jsUW.contains("TARGET_W = 2560"))
        XCTAssertTrue(jsUW.contains("TARGET_H = 1080"))

        let js1600 = GFNUserScripts.displayOverrideJS(for: .p1600) ?? ""
        XCTAssertTrue(js1600.contains("TARGET_W = 2560"))
        XCTAssertTrue(js1600.contains("TARGET_H = 1600"))

        let jsUW1440 = GFNUserScripts.displayOverrideJS(for: .ultrawide1440) ?? ""
        XCTAssertTrue(jsUW1440.contains("TARGET_W = 3440"))
        XCTAssertTrue(jsUW1440.contains("TARGET_H = 1440"))

        let js4K = GFNUserScripts.displayOverrideJS(for: .p4k) ?? ""
        XCTAssertTrue(js4K.contains("TARGET_W = 3840"))
        XCTAssertTrue(js4K.contains("TARGET_H = 2160"))

        let js5K = GFNUserScripts.displayOverrideJS(for: .p5k) ?? ""
        XCTAssertTrue(js5K.contains("TARGET_W = 5120"))
        XCTAssertTrue(js5K.contains("TARGET_H = 2880"))

        let fillOn = GFNUserScripts.fillScreenJS(enabled: true)
        XCTAssertTrue(fillOn.contains("object-fit: cover"))
        XCTAssertTrue(fillOn.contains("applyFill(true)"))

        let rtcAuto = GFNUserScripts.webRTCMonitorJS(codecPreference: .auto)
        XCTAssertTrue(rtcAuto.contains("plyxGFNStats"))
        XCTAssertTrue(rtcAuto.contains("inbound-rtp"))
        XCTAssertTrue(rtcAuto.contains("window.__plyxGFNCodecPreference = 'auto'"))

        let rtcH264 = GFNUserScripts.webRTCMonitorJS(codecPreference: .h264Only)
        XCTAssertTrue(rtcH264.contains("window.__plyxGFNCodecPreference = 'h264Only'"))
        XCTAssertTrue(rtcH264.contains("setCodecPreferences"))
    }

    func testQuantizedPayloadDeduplicatesUnchangedStates() {
        var s1 = ProcessedInputState.neutral
        s1.leftStick = Vec2(x: 0.25001, y: -0.5)
        s1.pressedButtons = [.home, .a]

        var s2 = s1
        s2.leftStick = Vec2(x: 0.250014, y: -0.5)
        s2.timestamp = 99.0

        let p1 = GFNButtonBitmask.quantizedPayload(for: s1, connected: true, includeMouseDelta: false)
        let p2 = GFNButtonBitmask.quantizedPayload(for: s2, connected: true, includeMouseDelta: false)
        XCTAssertEqual(p1, p2)
        XCTAssertEqual(p1.mask & (UInt32(1) << 16), UInt32(1) << 16)

        var s3 = s1
        s3.mouseDelta = Vec2(x: 3, y: -2)
        let p3 = GFNButtonBitmask.quantizedPayload(for: s3, connected: true, includeMouseDelta: true)
        XCTAssertNotEqual(p1, p3)
        XCTAssertEqual(p3.dx, 30_000)
        XCTAssertEqual(p3.dy, -20_000)
    }
}
