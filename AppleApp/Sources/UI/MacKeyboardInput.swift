#if os(macOS)
import AppKit
import SwiftUI

/// SwiftUI focus can lag behind the toolbar's AppKit field editor. Bare player
/// keys must leave that editor alone, including search, playlist names and sheets.
enum MacKeyboardInput {
    @MainActor static var isEditingText: Bool {
        let responder = NSApp.keyWindow?.firstResponder
        if let editor = responder as? NSTextView { return editor.isEditable }
        if let field = responder as? NSTextField { return field.isEditable }
        return false
    }

    /// No key held besides the key itself. A real keyboard's arrows also carry
    /// `.numericPad` and `.function`, so "no modifiers at all" never matches them.
    static func isBare(_ modifiers: EventModifiers) -> Bool {
        modifiers.isDisjoint(with: [.command, .option, .control, .shift])
    }

    /// Whether ← and → are for something other than the queue: text, a native
    /// control that steps with them, or a sheet or popover in front.
    @MainActor static var arrowsBelongElsewhere: Bool {
        if isEditingText { return true }
        guard let window = NSApp.keyWindow else { return false }
        // A popover is a child window of the one it hangs from.
        if window.attachedSheet != nil || window.sheetParent != nil || window.parent != nil { return true }
        var view = window.firstResponder as? NSView
        while let current = view {
            if current is NSSlider || current is NSSegmentedControl || current is NSStepper
                || current is NSPopUpButton || current is NSDatePicker
                || current is NSTableView || current is NSCollectionView { return true }
            view = current.superview
        }
        return false
    }
}
#endif
