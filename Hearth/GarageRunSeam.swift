#if DEBUG
import AppIntents
import Foundation
import HearthKit
import UIKit

/// Only in a throwaway tree, never in Hearth. Two made-up garages, Goodnight on at any hour, and the real Goodnight
/// action. It takes background time, as a UI test can only start it from the app.
@MainActor enum GarageRunSeam {
    static func apply() {
        let arguments = ProcessInfo.processInfo.arguments
        let setup = arguments.contains("-garageRunSetup"), runs = arguments.contains("-garageRunGoodnight")
        guard setup || runs else { return }
        // Only ever the loopback stub's house.
        guard var config = HaConfigStore.load(), TapMatrixSeams.loopbackStub(config.baseUrl) != nil else { return NSLog("GARAGERUN not the stub's house") }
        config.doorIdsJson = #"["cover.garage_door","cover.side_gate"]"#
        do { try HaConfigStore.save(config) } catch { return NSLog("GARAGERUN config: %@", String(describing: error)) }
        let hour = Calendar.current.component(.hour, from: .now)
        GoodnightStore.save(GoodnightConfig(enabled: true, startHour: (hour + 23) % 24, endHour: (hour + 2) % 24, armMode: .night))
        if setup { Task { NSLog("GARAGERUN notifications allowed: %d", await HouseNotify.requestPermission() ? 1 : 0) } }
        guard runs else { return }
        Task {
            try? await Task.sleep(for: .seconds(4))   // the UI test's launch is over before the Mac may stop Hearth
            guard let house = HaConfigStore.load(), TapMatrixSeams.loopbackStub(house.baseUrl) != nil else { return NSLog("GARAGERUN not the stub's house") }
            let time = UIApplication.shared.beginBackgroundTask()
            if time == .invalid { NSLog("GARAGERUN no background time") }
            do { _ = try await RunGoodnightIntent().perform() } catch { NSLog("GARAGERUN Goodnight: %@", String(describing: error)) }
            NSLog("GARAGERUN Goodnight ended")
            try? await Task.sleep(for: .seconds(2))
            UIApplication.shared.endBackgroundTask(time)
        }
    }
}
#endif
