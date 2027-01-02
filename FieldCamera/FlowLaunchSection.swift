import SwiftUI

/// Only Shortcuts on this iPhone can create the personal automation.
/// The Open App action brings the camera forward without pressing the shutter.
struct FlowLaunchSection: View {
    let recording: Bool

    var body: some View {
        Section("Open Field Camera with Flow 2") {
            DisclosureGroup("Set up on this iPhone") {
                Text("1. Pair the Flow 2 in Bluetooth settings. Close the Insta360 app.")
                Text("2. In Shortcuts, tap Automation → + → Bluetooth. Choose the Flow 2 and connect when prompted.")
                Text("3. Choose the connection trigger and Run Immediately. Add Open App, choose Field Camera and save.")
                Text("4. Unlock the phone and power the gimbal off and on. If Shortcuts cannot see it or nothing opens, open Field Camera manually.")
                if let url = URL(string: "shortcuts://") {
                    Link("Open Shortcuts", destination: url)
                        .disabled(recording)
                }
                if recording { Text("Finish recording before switching apps.") }
            }
        }
    }
}
