import Foundation
import Testing
@testable import agtermCore

let iconSVG = Data(#"<?xml version="1.0"?><!-- logo --><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"/>"#.utf8)

func iconPNG(width: Int = 16, height: Int = 16) -> Data {
    func be32(_ value: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) } }
    return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + be32(13) + Array("IHDR".utf8) + be32(width) + be32(height)
        + [8, 6, 0, 0, 0])
}

func rejection<T>(_ result: Result<T, RowIconRejection>) -> String? {
    if case .failure(let rejection) = result { return rejection.message }
    return nil
}

func makeIconStore() -> IconStore {
    IconStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("agterm-icons-\(UUID().uuidString)"))
}

struct RowIconTests {
    @Test func aRowShowsItsStatesImageForTheThemeThenTheStatesOtherOne() {
        let icon = RowIcon(normalLight: "l", normalDark: "d", markedLight: "ml")
        #expect(icon.imageName(marked: false, dark: false) == "l")
        #expect(icon.imageName(marked: false, dark: true) == "d")
        #expect(icon.imageName(marked: true, dark: true) == "ml")
        #expect(RowIcon(normalLight: "l").imageName(marked: true, dark: false) == nil)
    }

    @Test func applyingSetsTheChosenVariantsAndClearsToNil() {
        let set = RowIcon.applying(.set("a", variants: RowIconVariant.variants(marked: false, dark: nil)), to: nil)
        #expect(set == RowIcon(normalLight: "a", normalDark: "a"))
        let dark = RowIcon.applying(.set("b", variants: [.normalDark]), to: set)
        #expect(dark == RowIcon(normalLight: "a", normalDark: "b"))
        #expect(RowIcon.applying(.clear(RowIconVariant.variants(marked: nil, dark: nil)), to: dark) == nil)
        #expect(RowIcon().orNil == nil)
    }

    @Test func decodingDropsANameOutsideTheStore() throws {
        let name = UUID().uuidString.lowercased() + ".svg"
        let json = #"{"normalLight":"\#(name)","normalDark":"../../etc/passwd","markedLight":"\#(name.uppercased())"}"#
        let icon = try JSONDecoder().decode(RowIcon.self, from: Data(json.utf8))
        #expect(icon == RowIcon(normalLight: name))
    }

    @Test(arguments: [
        (Data(), "the image is empty"),
        (Data("hello".utf8), "the image is neither SVG nor PNG"),
        (Data("<html><svg/></html>".utf8), "the image is neither SVG nor PNG"),
        (iconPNG(width: 513), "the PNG is 513x16; the limit is 512x512"),
        (Data(repeating: 0x20, count: RowIconFormat.maxBytes + 1), "the image is 32769 bytes; the limit is 32768"),
    ])
    func detectRefusesWhatIsNotASmallSVGOrPNG(_ tc: (Data, String)) {
        #expect(RowIconFormat.detect(tc.0) == .failure(RowIconRejection(tc.1)))
    }

    @Test func detectReadsSVGPastItsPrologAndPNGByItsSignature() {
        #expect(RowIconFormat.detect(iconSVG) == .success(.svg))
        #expect(RowIconFormat.detect(iconPNG()) == .success(.png))
    }

    @Test func requestParseReadsStateThemeAndImage() throws {
        var args = ControlArgs(mode: "set")
        args.iconData = iconSVG.base64EncodedString()
        args.iconState = "marked"
        args.iconTheme = "dark"
        let request = try RowIconRequest.parse(args, command: "session.icon").get()
        #expect(request == RowIconRequest(image: iconSVG, marked: true, dark: true))
        #expect(request.words == ["set", "--data=" + iconSVG.base64EncodedString(), "--state=marked", "--theme=dark"])
        #expect(try RowIconRequest.parse(ControlArgs(mode: "clear"), command: "session.icon").get().words == ["clear"])
    }

    @Test(arguments: [
        (ControlArgs(mode: "set"), "workspace.icon set requires an image"),
        (ControlArgs(mode: "paint"), "invalid icon mode: paint (set|clear)"),
        (ControlArgs(), "invalid icon mode:  (set|clear)"),
    ])
    func requestParseRefusesAMissingImageOrMode(_ tc: (ControlArgs, String)) {
        #expect(RowIconRequest.parse(tc.0, command: "workspace.icon") == .failure(RowIconRejection(tc.1)))
    }

    @Test func requestParseRefusesBadStateThemeAndBytes() {
        var state = ControlArgs(mode: "clear")
        state.iconState = "focused"
        #expect(RowIconRequest.parse(state, command: "c") == .failure(RowIconRejection("invalid icon state: focused (normal|marked)")))
        var theme = ControlArgs(mode: "clear")
        theme.iconTheme = "dusk"
        #expect(RowIconRequest.parse(theme, command: "c") == .failure(RowIconRejection("invalid icon theme: dusk (light|dark)")))
        var notBase64 = ControlArgs(mode: "set")
        notBase64.iconData = "%%"
        #expect(RowIconRequest.parse(notBase64, command: "c") == .failure(RowIconRejection("c set: the image is not base64")))
        var clearWithImage = ControlArgs(mode: "clear")
        clearWithImage.iconData = iconSVG.base64EncodedString()
        #expect(RowIconRequest.parse(clearWithImage, command: "c") == .failure(RowIconRejection("c clear takes no image")))
    }

    @Test func aSetWithNoStateIsTheNormalStateInBothThemes() throws {
        let store = makeIconStore()
        let update = try RowIconRequest(image: iconSVG).update(in: store).get()
        guard case .set(let name, let variants) = update else { Issue.record("not a set"); return }
        #expect(variants == [.normalLight, .normalDark])
        #expect(store.data(named: name) == iconSVG)
        #expect(try RowIconRequest(image: nil, dark: true).update(in: store).get() == .clear([.normalDark, .markedDark]))
    }
}

struct IconStoreTests {
    @Test func putReusesTheNameOfIdenticalBytes() throws {
        let store = makeIconStore()
        let first = try store.put(iconSVG).get()
        #expect(try store.put(iconSVG).get() == first)
        #expect(first.hasSuffix(".svg") && IconStore.isValidName(first))
        #expect(try store.put(iconPNG()).get() != first)
    }

    @Test func storeRefusesANameThatDoesNotMatchTheBytes() {
        let store = makeIconStore()
        let name = UUID().uuidString.lowercased() + ".png"
        #expect(rejection(store.store(iconSVG, named: name)) == "icon \(name) is not svg")
        #expect(rejection(store.store(iconSVG, named: "../x.svg")) == "invalid icon name: ../x.svg")
        #expect(!store.contains(name))
    }
}

@MainActor
struct AppStoreIconTests {
    private let svgNormal = ControlIconUpdate.set("a.svg", variants: [.normalLight, .normalDark])

    @Test func setIconReportsOnlyARealChange() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: work.id, cwd: "/a"))

        #expect(store.setIcon(svgNormal, forSession: session.id))
        #expect(session.icon == RowIcon(normalLight: "a.svg", normalDark: "a.svg"))
        #expect(!store.setIcon(svgNormal, forSession: session.id))
        #expect(store.setIcon(svgNormal, forWorkspace: work.id))
        #expect(store.workspaces.first { $0.id == work.id }?.icon == session.icon)
        #expect(!store.setIcon(svgNormal, forSession: UUID()))
        if let root = store.rootWorkspace { #expect(!store.setIcon(svgNormal, forWorkspace: root.id)) }
    }

    @Test func iconsRoundTripThroughTheSnapshotAndReadBackOnTheTree() throws {
        let name = UUID().uuidString.lowercased() + ".svg"
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: work.id, cwd: "/a"))
        store.setIcon(.set(name, variants: [.markedDark]), forSession: session.id)
        store.setIcon(.set(name, variants: [.normalLight]), forWorkspace: work.id)

        let restored = makeStore()
        restored.restore(from: try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(store.snapshot())))
        let restoredWork = try #require(restored.workspaces.first { $0.id == work.id })
        #expect(restoredWork.icon == RowIcon(normalLight: name))
        #expect(restoredWork.sessions.first?.icon == RowIcon(markedDark: name))

        let node = try #require(store.controlTree().workspaces.first { $0.id == work.id.uuidString })
        #expect(node.icon == RowIcon(normalLight: name))
        #expect(node.sessions.first?.icon == RowIcon(markedDark: name))
    }

    @Test func aRowWithNoIconWritesNoIconKey() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        _ = try #require(store.addSession(toWorkspace: work.id, cwd: "/a"))

        let snapshot = try String(decoding: JSONEncoder().encode(store.snapshot()), as: UTF8.self)
        let tree = try String(decoding: JSONEncoder().encode(store.controlTree()), as: UTF8.self)

        #expect(!snapshot.contains("\"icon\"") && !tree.contains("\"icon\""))
    }
}

@MainActor
struct ControlDispatcherIconTests {
    @Test func setStoresTheImageAndRoutesItsName() async throws {
        let actions = MockControlActions()
        actions.iconStore = makeIconStore()
        var args = ControlArgs(mode: "set", window: "w")
        args.iconData = iconSVG.base64EncodedString()
        args.iconState = "marked"

        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionIcon, target: "s", args: args))

        #expect(response == ControlResponse(ok: true))
        let name = try #require(try actions.iconStore?.put(iconSVG).get())
        #expect(actions.calls == [.sessionIcon(target: "s", window: "w", .set(name, variants: [.markedLight, .markedDark]))])
    }

    @Test func clearRoutesToTheWorkspaceAction() async {
        let actions = MockControlActions()
        actions.iconStore = makeIconStore()
        var args = ControlArgs(mode: "clear")
        args.iconTheme = "light"

        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .workspaceIcon, target: "ws", args: args))

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.workspaceIcon(target: "ws", window: nil, .clear([.normalLight, .markedLight]))])
    }

    @Test func aRefusedImageReachesNoAction() async {
        let actions = MockControlActions()
        actions.iconStore = makeIconStore()
        var args = ControlArgs(mode: "set")
        args.iconData = Data("plain text".utf8).base64EncodedString()

        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionIcon, args: args))

        #expect(response == ControlResponse(ok: false, error: "the image is neither SVG nor PNG"))
        #expect(actions.calls.isEmpty)
    }

    @Test func aHostWithNoIconStoreRefusesEveryIconCommand() async {
        let dispatcher = ControlDispatcher(actions: MockControlActions())
        for cmd in [Command.sessionIcon, .workspaceIcon, .iconGet] {
            let response = await dispatcher.dispatch(ControlRequest(cmd: cmd, args: ControlArgs(mode: "clear")))
            #expect(response?.ok == false)
            #expect(response?.error?.contains(cmd.rawValue) == true)
        }
    }

    @Test func getAnswersTheStoredBytes() async throws {
        let actions = MockControlActions()
        let store = makeIconStore()
        actions.iconStore = store
        let name = try store.put(iconPNG()).get()
        var args = ControlArgs()
        args.icon = name
        let dispatcher = ControlDispatcher(actions: actions)

        let found = await dispatcher.dispatch(ControlRequest(cmd: .iconGet, args: args))
        let absent = UUID().uuidString.lowercased() + ".png"
        args.icon = absent
        let missing = await dispatcher.dispatch(ControlRequest(cmd: .iconGet, args: args))
        args.icon = "../secret"
        let invalid = await dispatcher.dispatch(ControlRequest(cmd: .iconGet, args: args))

        #expect(found?.result?.iconData == iconPNG().base64EncodedString())
        #expect(missing == ControlResponse(ok: false, error: "no icon \(absent)"))
        #expect(invalid == ControlResponse(ok: false, error: "icon.get requires an icon name"))
    }
}
