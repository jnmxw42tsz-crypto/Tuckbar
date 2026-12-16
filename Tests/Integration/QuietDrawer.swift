
// Compiled with Drawer.swift only in opt-in test bundles. Let the real
// panel lay out and publish its controls without taking focus or showing
// synthetic notifications. Production still monitors normal user input.
extension Drawer {
    func prepareForTesting() {
        precondition(!isVisible)
        monitorsOutsideClicks = false
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0
        panel.hasShadow = false
        panel.setAccessibilityElement(false)
    }
}
