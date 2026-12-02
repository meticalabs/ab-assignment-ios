import Foundation

enum IngestResponse: Sendable, Equatable {
    case status(Int)
    case timedOut
    case error(String)
}

protocol IngestTransport: Sendable {
    func post(url: URL, apiKey: String, body: Data, completion: @escaping @MainActor @Sendable (IngestResponse) -> Void)
}

final class URLSessionIngestTransport: IngestTransport {
    static let timeoutSeconds: TimeInterval = 20

    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.timeoutIntervalForRequest = Self.timeoutSeconds
        configuration.timeoutIntervalForResource = Self.timeoutSeconds
        session = URLSession(configuration: configuration)
    }

    func post(url: URL, apiKey: String, body: Data, completion: @escaping @MainActor @Sendable (IngestResponse) -> Void)
    {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "X-API-KEY")
        request.httpBody = body
        session.dataTask(with: request) { _, response, error in
            let result = Self.response(response, error)
            Task { @MainActor in completion(result) }
        }.resume()
    }

    private static func response(_ response: URLResponse?, _ error: (any Error)?) -> IngestResponse {
        if let httpResponse = response as? HTTPURLResponse {
            return .status(httpResponse.statusCode)
        }
        guard let error else {
            preconditionFailure("URLSession finished without an HTTP response or an error")
        }
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return .timedOut
        }
        return .error(error.localizedDescription)
    }
}
