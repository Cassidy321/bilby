import Foundation

func logDescription(of error: any Error) -> String {
    let error = error as NSError
    return "\(error.domain) \(error.code)"
}
