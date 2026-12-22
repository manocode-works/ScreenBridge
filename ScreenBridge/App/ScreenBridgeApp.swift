import SwiftUI

@main
struct ScreenBridgeApp: App {
    @AppStorage("displayScalingMode") private var scalingMode: DisplayScalingMode = .fit
    @AppStorage("viewerPictureV2") private var viewerPicture: PictureMode = .natural
    @AppStorage("preferredMode") private var mode = AppMode.receiver.rawValue

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .toolbar) {
                Picker("Scaling", selection: $scalingMode) {
                    ForEach(DisplayScalingMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                if mode == AppMode.receiver.rawValue {
                    Picker("Picture", selection: $viewerPicture) {
                        ForEach(PictureMode.allCases, id: \.self) { picture in
                            Text(picture.rawValue).tag(picture)
                        }
                    }
                }
            }
        }
    }
}

