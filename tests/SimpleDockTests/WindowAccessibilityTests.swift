import ApplicationServices
import Testing

@testable import SimpleDock

/// Preserves Finder windows when minimizing changes the subrole reported by macOS.
struct WindowAccessibilityTests {
    @Test func recognizesMinimizedFinderDialogsAndOrdinaryWindows() {
        #expect(WindowAccessibility.includesWindow(role: kAXWindowRole, subrole: kAXStandardWindowSubrole, isMinimized: false))
        #expect(WindowAccessibility.includesWindow(role: kAXWindowRole, subrole: kAXDialogSubrole, isMinimized: true))
        #expect(!WindowAccessibility.includesWindow(role: kAXWindowRole, subrole: kAXDialogSubrole, isMinimized: false))
        #expect(!WindowAccessibility.includesWindow(role: kAXWindowRole, subrole: kAXFloatingWindowSubrole, isMinimized: true))
    }

    @Test func recognizesWindowRoleWithoutASubroleWhenMinimizeStateIsAvailable() {
        #expect(WindowAccessibility.includesWindow(role: kAXWindowRole, subrole: nil, isMinimized: false))
        #expect(!WindowAccessibility.includesWindow(role: kAXWindowRole, subrole: nil, isMinimized: nil))
        #expect(!WindowAccessibility.includesWindow(role: kAXButtonRole, subrole: nil, isMinimized: true))
    }

    @Test func includesHiddenTextEditDocumentsThatStillExposeAMinimizeControl() {
        #expect(WindowAccessibility.includesWindow(
            role: kAXWindowRole, subrole: kAXDialogSubrole, isMinimized: false, isHidden: true, hasMinimizeControl: true
        ))
        #expect(!WindowAccessibility.includesWindow(
            role: kAXWindowRole, subrole: kAXDialogSubrole, isMinimized: false, isHidden: true
        ))
    }
}
