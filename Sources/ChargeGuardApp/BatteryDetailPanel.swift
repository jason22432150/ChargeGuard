#if os(macOS)
import SwiftUI
import ChargeGuardCore

struct BatteryDetailPanel: View {
    let value: ReadOnlyPresentation?
    @State private var expanded = false

    private var health: String {
        guard value?.phase == .observed else { return tr("無法取得") }
        switch value?.systemHealth {
        case .good?: return tr("良好")
        case .fair?: return tr("普通")
        case .poor?: return tr("較差")
        case nil: return tr("無法取得")
        }
    }
    private func duration(_ minutes: Int) -> String {
        tr("{0} 小時 {1} 分鐘", String(minutes / 60), String(minutes % 60))
    }
    private var estimate: String {
        switch BatteryPanelEstimate.evaluate(value) {
        case .untilFull(let minutes): return tr("預估充滿：{0}", duration(minutes))
        case .untilEmpty(let minutes): return tr("預估剩餘：{0}", duration(minutes))
        case .externalPower: return tr("外部供電，無剩餘時間估計")
        case .unavailable: return tr("時間估計無法取得")
        }
    }
    private func row(_ label: String, _ metric: BatteryMetric?, decimals: Int = 0,
                     signed: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
            Spacer(minLength: 8)
            if let metric {
                Text(String(format: signed ? "%+.*f %@" : "%.*f %@", decimals, metric.value, metric.unit))
                    .monospacedDigit()
                    .help(metric.source + tr(" · 未驗證診斷值"))
            } else {
                Text("—").foregroundStyle(.secondary)
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(estimate).font(.callout)
            HStack {
                Text(tr("系統健康狀態"))
                Spacer()
                Text(health).help(tr("macOS IOPS 回報的 Good / Fair / Poor，非最大容量百分比"))
            }.font(.callout)
            DisclosureGroup(tr("詳細電池資訊"), isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(tr("IORegistry 診斷候選值 · 未經實機驗證"))
                        .font(.caption).foregroundStyle(.secondary)
                    let d = value?.diagnosticDetails
                    row(tr("目前容量"), d?.currentCapacity)
                    row(tr("設計容量"), d?.designCapacity)
                    row(tr("滿充容量"), d?.fullChargeCapacity)
                    row(tr("名目容量"), d?.nominalCapacity)
                    row(tr("容量健康估算"), d?.estimatedCapacityHealth, decimals: 1)
                    row(tr("循環次數"), d?.cycleCount)
                    Divider()
                    row(tr("電池電壓"), d?.voltage)
                    row(tr("電池電流"), d?.current, signed: true)
                    row(tr("電池功率估算"), d?.estimatedBatteryPower, decimals: 2, signed: true)
                    Text(tr("容量比例不等於系統最大容量；正功率為充電方向、負功率為放電方向，僅為電池估算，不代表整機耗電。缺值以 — 表示。"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 8)
            }
            .font(.callout)
        }
    }
}
#endif
