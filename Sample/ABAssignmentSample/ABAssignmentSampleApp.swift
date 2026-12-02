import SwiftUI

@main
struct ABAssignmentSampleApp: App {
    private let launch = SampleModel.launch()

    var body: some Scene {
        WindowGroup {
            switch launch {
            case .success(let model):
                SampleScreen(model: model)
            case .failure(let error):
                LaunchErrorScreen(message: error.description)
            }
        }
    }
}
