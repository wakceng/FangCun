// Pure state-sequence checks: compile the production monitor source, but never
// instantiate a monitor, NSApplication, event hook, or hardware service.
import AppKit

@main
struct PopoverDismissalChecks {
    static func main() {
        var count = 0
        func check(_ condition: Bool) { precondition(condition); count += 1 }
        var state = PopoverDismissalState()
        check(!state.takeDismissal())
        check(state.outsideInteraction())
        check(state.takeDismissal())
        check(!state.takeDismissal())

        // An outside click cancels the native menu first, then its parent.
        state = PopoverDismissalState()
        check(!state.setMenuTracking(true))
        check(!state.outsideInteraction())
        check(!state.takeDismissal())
        check(state.setMenuTracking(false))
        check(state.takeDismissal())
        check(!state.takeDismissal())

        // Opening/cancelling the menu does not disable later outside clicks.
        state = PopoverDismissalState()
        check(!state.setMenuTracking(true))
        check(!state.setMenuTracking(false))
        check(state.outsideInteraction())
        check(state.takeDismissal())

        // AppKit can close the menu before sending its selected item action.
        state = PopoverDismissalState()
        check(!state.setMenuTracking(true))
        check(!state.outsideInteraction())
        check(state.setMenuTracking(false))
        state.menuActionWillRun()
        check(!state.takeDismissal())

        // The reverse callback order also preserves a selected action/error.
        state = PopoverDismissalState()
        check(!state.setMenuTracking(true))
        check(!state.outsideInteraction())
        state.menuActionWillRun()
        check(!state.setMenuTracking(false))
        check(!state.takeDismissal())

        // Several native callbacks still result in one close request.
        check(state.outsideInteraction())
        check(state.outsideInteraction())
        check(state.takeDismissal())
        check(!state.takeDismissal())
        print("Popover dismissal checks passed (\(count) assertions); no monitors, UI, permissions, or hardware started.")
    }
}
