import Foundation

enum MenuBarDisplayMode: String, CaseIterable, Identifiable {
    case iconOnly, temperature, fanSpeed, combined
    var id: String { rawValue }
    var title: String {
        switch self {
        case .iconOnly: return "仅图标"
        case .temperature: return "CPU 温度"
        case .fanSpeed: return "风扇转速"
        case .combined: return "温度与转速"
        }
    }
}
