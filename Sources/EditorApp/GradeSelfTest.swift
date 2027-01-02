import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    /// Run with a LUT already loaded. Leave it in place for the removal check.
    func testGrade(_ check: (String, Bool, String) -> Void) async throws {
        guard let look = inspector.shownLook, let track = project?.tracks.first(where: { $0.kind == .main }),
              track.clips.count > 1 else { return check("two shots for a shared grade", false, "") }
        let id = JSONValue.string(look.id.raw)
        func button(_ title: String) -> NSButton? { inspector.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == title } }
        func section(_ key: String) -> FoldingSection? {
            inspector.allSubviews.compactMap { $0 as? FoldingSection }.first { $0.storageKey == "color." + key }
        }
        _ = try await call("look.assign", ["look": id, "clips": .array(track.clips.map { .string($0.id.raw) })])
        let title = "Changes affect \(track.clips.count) clips"
        let shown = await until { self.inspector.sharing.isHiddenOrHasHiddenAncestor == false && self.inspector.sharing.itemTitle(at: 0) == title }
        section("source")?.isOpen = false
        inspector.sharing.menu?.performActionForItem(at: 2)
        await pause(0.25)
        check("The Looks header counts all users and opens Source", shown && section("source")?.isOpen == true, title)
        section("source")?.isOpen = false
        _ = try await call("history.undo", [:])
        inspector.showTab("HSL")
        guard let picker = inspector.allSubviews.compactMap({ $0 as? ColorBandPicker }).first else { return check("HSL picker", false, "") }
        let ramp = slider("hue", in: inspector)?.style
        inspector.sample(.blue)
        let picked = await until { self.inspector.shownLook?.picked.count == look.picked.count + 1 }
        let chip = inspector.shownLook?.picked.last
        check("Sampling selects the new color, changes the ramp and reveals Reach",
              picked && chip.map { picker.selection == .picked($0.id) } == true && ramp != slider("hue", in: inspector)?.style
                  && slider("reach", in: inspector)?.isHiddenOrHasHiddenAncestor == false, "\(picker.selection)")
        let selection = picker.selection, n = await steps()
        inspector.sample(nil)
        await pause(0.1)
        check("Cancel keeps the selected sample", await steps() == n && picker.selection == selection, "")

        inspector.showTab("Curves")
        let curve: JSONValue = .array([.array([.number(0), .number(0.1)]), .array([.number(1), .number(1)])])
        _ = try await call("look.update", ["id": id, "temperature": .number(5), "curves": .object(["all": curve, "blue": curve])])
        _ = await until { self.inspector.shownLook?.curves.count == 2 }
        inspector.curveChannel.selectedIndex = 0
        inspector.curveChannel.onSelect?(0)
        button("Reset channel")?.performClick(nil)
        let one = await until { self.inspector.shownLook?.curves.count == 1 }
        check("Reset channel leaves the other curve and LUT", one && inspector.shownLook?.curves["blue"] != nil && inspector.shownLook?.lut == look.lut, "")
        let tabs = inspector.allSubviews.compactMap { $0 as? SegmentedChoice }.first { $0.accessibilityLabel() == "Color category" }
        let children = tabs?.accessibilityChildren() as? [ChoiceElement]
        if let tabs, let white = children?.first(where: { $0.accessibilityLabel()?.hasPrefix("White") == true }), let window {
            let box = tabs.convert(window.convertFromScreen(white.accessibilityFrame()), from: nil)
            let e = mouse(.rightMouseDown, NSPoint(x: box.midX, y: box.midY), in: tabs)
            let menu = tabs.menu(for: e)
            if menu?.items.first?.title == "Reset White" { menu?.performActionForItem(at: 0) }
        }
        let whiteReset = await until { self.inspector.shownLook?.temperature == 0 }
        check("Reset White from the tab menu leaves HSL, curves and LUT", whiteReset && inspector.shownLook?.picked.last == chip
              && inspector.shownLook?.curves.count == 1 && inspector.shownLook?.lut == look.lut, "")
        _ = try await call("look.update", ["id": id, "contrast": .number(10)])
        _ = await until { self.inspector.shownLook?.contrast == 10 }
        let graded = inspector.shownLook, before = await steps()
        button("Reset grade")?.performClick(nil)
        let clear = await until { self.inspector.shownLook == look.resetting(nil) }
        let count = await steps() - before
        check("Reset grade clears adjustments, curves, picks, LUT and dot", clear && section("looks")?.isDirty == false && button("Reset grade")?.isEnabled == false, "")
        if count > 0 { _ = try await call("history.undo", [:]) }
        let restored = await until { self.inspector.shownLook == graded }
        check("One undo brings the whole grade back", count == 1 && restored && section("looks")?.isDirty == true, "\(count) edits")
    }
}
