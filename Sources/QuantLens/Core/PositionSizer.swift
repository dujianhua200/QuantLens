import Foundation

// MARK: - 固定分数仓位（观察口径）

/// 按「单笔风险预算 / 止损距离」换算股数，纯函数。
///
/// 口径（设计第 04 节）：股数 = (资金 × 单笔风险%) / (入场价 − 止损价)，
/// 向下取整到 100 股整手；AMBER 制度风险预算减半，RED 只观察不计算。
/// 这是观察口径，不是仓位建议：不考虑总敞口、板块集中度与流动性，
/// T+1 下跳空可能使实际亏损超过风险预算。
enum PositionSizer {

    struct Result: Hashable {
        /// 建议股数（100 股整手）；0 表示不计算，原因见 reason
        var shares: Int
        /// 占用金额 = 股数 × 入场价
        var amount: Double
        /// 实际风险额 = 股数 × (入场价 − 止损价)，止损成交假设下的最大亏损
        var riskAmount: Double
        /// shares 为 0 时的原因；正常时为空
        var reason: String
    }

    /// - Parameters:
    ///   - capital: 总资金（元）
    ///   - riskFraction: 单笔风险比例，0.01 = 1%
    ///   - entry: 入场价
    ///   - stop: 止损价（须低于入场价）
    ///   - regime: 当前市场制度（AMBER 减半，RED 不计算）
    static func size(capital: Double, riskFraction: Double,
                     entry: Double, stop: Double,
                     regime: MarketRegime) -> Result {
        func zero(_ reason: String) -> Result {
            Result(shares: 0, amount: 0, riskAmount: 0, reason: reason)
        }
        if regime == .red {
            return zero("RED 退潮制度只观察，不计算仓位")
        }
        guard capital > 0, riskFraction > 0 else {
            return zero("资金或单笔风险%未设置")
        }
        guard entry > 0, stop > 0 else {
            return zero("入场价或止损价无效")
        }
        let riskPerShare = entry - stop
        guard riskPerShare > 0 else {
            return zero("止损价不低于入场价，风险距离≤0")
        }
        if capital < entry * 100 {
            return zero("资金不足一手（100 股）")
        }
        let budget = capital * riskFraction * regime.positionScale
        let rawShares = budget / riskPerShare
        var lots = Int(rawShares / 100)
        // 不超过资金能买的整手数
        let maxLots = Int(capital / (entry * 100))
        if lots > maxLots { lots = maxLots }
        if lots <= 0 {
            return zero("风险预算不足一手（100 股）")
        }
        let shares = lots * 100
        return Result(shares: shares,
                      amount: Double(shares) * entry,
                      riskAmount: Double(shares) * riskPerShare,
                      reason: "")
    }
}
