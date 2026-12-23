import Foundation

public enum MachineForm: Equatable, Sendable { case wide, short, dot }
public enum ToolbarShare {
    public static let toolsIdle = 184.0, toolsFocusRunning = 237.0, views2 = 76.0, views3 = 112.0
    public static let edge = 10.0, viewsGap = 14.0, itemGap = 8.0
    public static func free(windowWidth: Double, viewButtons: Int, focusRunning: Bool) -> Double {
        let views = viewButtons >= 3 ? views3 : views2
        let tools = focusRunning ? toolsFocusRunning : toolsIdle
        return max(0, (windowWidth - views) / 2 - tools - edge - 6)
    }
    public struct Choice: Equatable, Sendable { public var machine: MachineForm?; public var shape: PlanUsageShape }
    public static func choose(free: Double, windowWidth: Double, machine: [MachineForm: Double]?, shapes: [PlanUsageShape: Double]) -> Choice {
        if let machine {
            let options: [(MachineForm, [PlanUsageShape])] = [
                (.wide, [.full, .compact]),
                (.short, [.full, .compact, .tight, .higherOnly]),
                (.dot, PlanUsageShape.allCases)
            ]
            for (form, availableShapes) in options {
                guard form != .wide || windowWidth >= 1200 else { continue }
                for shape in availableShapes where (machine[form] ?? .infinity) + itemGap + (shapes[shape] ?? .infinity) <= free {
                    return Choice(machine: form, shape: shape)
                }
            }
        } else {
            for shape in PlanUsageShape.allCases where (shapes[shape] ?? .infinity) <= free {
                return Choice(machine: nil, shape: shape)
            }
        }
        return Choice(machine: machine == nil ? nil : .dot, shape: .higherOnly)
    }
}
