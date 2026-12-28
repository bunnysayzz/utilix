import Cocoa
import SwiftUI
import UtilixCore

// Manual NSApplication initialization for menu bar app
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate

// Set app activation policy to accessory (menu bar only)
app.setActivationPolicy(.accessory)

// Run the application
app.run()
