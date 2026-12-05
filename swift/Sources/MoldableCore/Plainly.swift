import Foundation

/// An error said plainly, as a sentence for the person using the app — not the
/// program's description of it: what happened, and where it helps what to do.
public func plainly(_ error: Error) -> String {
    switch error {
    case let refused as HTTPTransport.Refused:
        switch refused.status {
        case 401, 403: return "The server refused this: the access this device has doesn't allow it."
        case 404: return "The server has nothing at that address."
        case 500...: return "The server ran into a problem\(refused.message.isEmpty ? "" : " (\(refused.message))")."
        default: return refused.message.isEmpty ? "The server refused this (\(refused.status))." : refused.message
        }
    case let url as URLError:
        switch url.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return "This device is offline."
        case .cannotConnectToHost, .cannotFindHost, .timedOut, .dnsLookupFailed:
            return "The server can't be reached."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
            return "The server's certificate couldn't be trusted."
        default: return url.localizedDescription
        }
    case let failure as Core.Failure:
        return "This couldn't be drawn (\(failure.description))."
    // (every Swift error bridges to NSError, so `is NSError` is always true: what is
    // asked is whether it is one of Foundation's own, whose description is a dump)
    case let other as CustomStringConvertible where !(type(of: error) is NSError.Type):
        let text = other.description
        return text.prefix(1).uppercased() + text.dropFirst() + (text.hasSuffix(".") ? "" : ".")
    default:
        return error.localizedDescription
    }
}
