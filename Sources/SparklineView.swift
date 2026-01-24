import Charts
import SwiftUI

struct Sparkline<T: BinaryFloatingPoint>: View {
    let data: [T]
    let color: Color
    let showArea: Bool

    init(_ data: [T], color: Color = .green, showArea: Bool = true) {
        self.data = data
        self.color = color
        self.showArea = showArea
    }

    var body: some View {
        Chart {
            ForEach(Array(data.enumerated()), id: \.offset) { index, value in
                LineMark(
                    x: .value("Time", index),
                    y: .value("Value", Double(value))
                )
                .foregroundStyle(color)
                .interpolationMethod(.catmullRom)

                if showArea {
                    AreaMark(
                        x: .value("Time", index),
                        y: .value("Value", Double(value))
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [color.opacity(0.3), color.opacity(0.05)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .interpolationMethod(.catmullRom)
                }
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .frame(height: 20)
    }
}

struct OptionalSparkline: View {
    let data: [Double?]
    let color: Color

    init(_ data: [Double?], color: Color = .green) {
        self.data = data
        self.color = color
    }

    var body: some View {
        let validData = data.compactMap { $0 }
        if validData.isEmpty {
            Rectangle()
                .fill(Color.secondary.opacity(0.2))
                .frame(height: 20)
        } else {
            Sparkline(validData, color: color)
        }
    }
}
