/// Which microphone listening uses. The iPhone mic hears the whole room; AirPods
/// hear mostly the wearer (useful with the phone in a bag). When AirPods aren't
/// connected, capture falls back to the iPhone mic on its own.
public enum MicChoice: String, Codable, Sendable, CaseIterable, Hashable {
    case iPhone, airPods

    public var title: String {
        switch self {
        case .iPhone: "iPhone"
        case .airPods: "AirPods"
        }
    }

    public var detail: String {
        switch self {
        case .iPhone: "Best for groups and rooms"
        case .airPods: "Best for your own voice"
        }
    }

    public var symbol: String {
        switch self {
        case .iPhone: "iphone"
        case .airPods: "airpodspro"
        }
    }

    public var other: MicChoice { self == .iPhone ? .airPods : .iPhone }
}
