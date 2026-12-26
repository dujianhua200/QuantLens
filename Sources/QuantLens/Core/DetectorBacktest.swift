import Foundation

// MARK: - 检测器 Walk-forward 回测（单票历史回放）

/// 对单只股票的日线历史回放 `TradePointEngine` 全部买卖点，逐笔模拟成交。
///
/// 成交模拟口径（A 股语义，设计第 04/07 节）：
/// - 信号在第 i 根收盘后成立，买入按第 i+1 根开盘价；开盘涨停买不到，记未成交；
///   开盘已跌破止损价的信号视为失效，同样记未成交。
/// - T+1：买入当日不能卖；止损/目标从买入次日起按后续 K 线 OHLC 判定，
///   同一根同时触及止损与目标时按先止损（保守口径）。
/// - 跳空低开破止损按开盘价卖出；跌停一字板卖不掉，顺延到能卖的那天。
/// - 持仓期间出现卖点信号（S1/S2/S3），次日开盘退出；卖点不单独开仓
///   （A 股不能做空），只作退出触发计入。
/// - 时间退出：各形态最大持有天数取设计文件「持有」列上限
///   （B1 10 / B2 8 / B3 7 / B4 5 / B5 8 / B6 次日 / B7 10，均为买入日之后的天数）。
/// - 成本假设：佣金双边 0.025%、卖出印花税 0.05%、滑点单边 0.1%。
/// - 每笔信号独立模拟（允许重叠持仓），不做组合资金约束。
///
/// Walk-forward 切分：前 70% K 线为样本内、后 30% 为样本外，按信号所在位置归段；
/// 信号生成只读 ≤ 信号日数据（无前视），成交模拟读未来 K 线不算信号前视。
/// 这是单票历史回放，样本量通常很小，未经全市场验证，不构成收益承诺。
enum DetectorBacktest {

    // MARK: 成本假设

    /// 佣金（双边，比例）
    static let commissionRate = 0.00025
    /// 卖出印花税（比例）
    static let stampTaxRate = 0.0005
    /// 滑点（单边，比例）
    static let slippageRate = 0.001

    static let costAssumptionText =
        "成本假设：佣金双边 0.025%、卖出印花税 0.05%、滑点单边 0.1%"

    // MARK: 结果类型

    enum ExitReason: String, Hashable {
        case stopLoss = "止损"
        case target = "目标"
        case timeLimit = "时间退出"
        case sellSignal = "卖点退出"
        case dataEnd = "数据结束"
    }

    struct Trade: Hashable {
        var kind: TradePointKind
        var signalIndex: Int
        var entryIndex: Int
        var exitIndex: Int
        /// 含滑点的买入价
        var entryPrice: Double
        /// 含滑点的卖出价
        var exitPrice: Double
        /// 扣全部成本后的每股净收益
        var netPerShare: Double
        /// 净收益 / 初始风险（买入价 − 止损价）
        var rMultiple: Double
        var holdDays: Int
        var exitReason: ExitReason
        /// 触发退出的卖点形态（exitReason 为 sellSignal 时）
        var exitSignalKind: TradePointKind?
    }

    struct Stats: Hashable {
        var signalCount: Int = 0
        var filledCount: Int = 0
        var unfilledCount: Int = 0
        /// 数据结束时仍未平仓（T+1 卖不掉）的笔数，不计入胜率/期望
        var openCount: Int = 0
        var winCount: Int = 0
        var winRate: Double = 0
        /// 期望 R（已平仓笔的平均 R）
        var expectancyR: Double = 0
        /// 利润因子 = 盈利 R 之和 / |亏损 R 之和|；无亏损笔时为无穷大
        var profitFactor: Double = 0
        var avgHoldDays: Double = 0
        var sellSignalExitCount: Int = 0
    }

    struct Segment: Hashable {
        var overall = Stats()
        var byKind: [TradePointKind: Stats] = [:]
        var trades: [Trade] = []
    }

    struct Result: Hashable {
        var candleCount: Int
        /// 样本内/外切分下标：信号下标 < splitIndex 为样本内
        var splitIndex: Int
        var inSample = Segment()
        var outOfSample = Segment()
        /// 全部卖点信号数（作退出触发用，不单独开仓）
        var sellSignalCount: Int = 0
    }

    /// 各形态最大持有天数（买入日之后的天数，设计「持有」列上限）。
    static func maxHoldDays(for kind: TradePointKind) -> Int {
        switch kind {
        case .trendTemplateBreakout: return 10
        case .rangeBreakout: return 8
        case .maPullback: return 7
        case .momentumSurge: return 5
        case .secondWave: return 8
        case .confirmedReversal: return 1
        case .meanReversion: return 10
        case .trendBreakdown, .greedyTop, .supportBreak: return 0
        }
    }

    // MARK: 主入口

    /// 回放全部买卖点并模拟。`limitUp` 为涨跌停幅度（小数，0 表示无涨跌停）。
    static func run(candles: [Candle], security: Security, limitUp: Double) -> Result {
        let splitIndex = Int(Double(candles.count) * 0.7)
        var result = Result(candleCount: candles.count, splitIndex: splitIndex)
        guard candles.count >= 40 else { return result }

        let data = StockData(security: security, quote: nil, candles: candles,
                             fundFlow: nil, fundFlowHistory: [])
        let ctx = MarketContext.build(from: data)
        let evaluated = TradePointEngine.evaluateAll(ctx: ctx, from: 30, limitUp: limitUp,
                                                     gates: .unknown)
        let points = evaluated.points

        var sellByIndex: [Int: TradePointKind] = [:]
        for p in points where p.direction == .sell {
            result.sellSignalCount += 1
            if sellByIndex[p.index] == nil {
                sellByIndex[p.index] = p.kind
            }
        }

        for p in points where p.direction == .buy {
            let outcome = simulate(signal: p, candles: candles,
                                   limitUp: limitUp, sellByIndex: sellByIndex)
            if p.index < splitIndex {
                accumulate(&result.inSample, signal: p, outcome: outcome)
            } else {
                accumulate(&result.outOfSample, signal: p, outcome: outcome)
            }
        }
        finalize(&result.inSample)
        finalize(&result.outOfSample)
        return result
    }

    // MARK: 单笔模拟

    private enum Outcome {
        case unfilled
        case open
        case closed(Trade)
    }

    private static func simulate(signal p: TradePointSignal, candles: [Candle],
                                 limitUp: Double,
                                 sellByIndex: [Int: TradePointKind]) -> Outcome {
        // B6 触发价就是触发日开盘价（信号下标即买入日），其余形态次日开盘买入
        let entryIndex = p.kind == .confirmedReversal ? p.index : p.index + 1
        guard entryIndex < candles.count, entryIndex >= 1 else { return .unfilled }
        let entryBar = candles[entryIndex]
        let signalClose = candles[entryIndex - 1].close
        // 开盘涨停买不到
        if limitUp > 0, signalClose > 0 {
            let limitPrice = signalClose * (1 + limitUp)
            if entryBar.open >= limitPrice * 0.995 { return .unfilled }
        }
        // 开盘已破止损：信号失效
        guard entryBar.open > p.stopLoss, entryBar.open > 0 else { return .unfilled }

        let entryPrice = entryBar.open * (1 + slippageRate)
        let initialRisk = entryPrice - p.stopLoss
        guard initialRisk > 0 else { return .unfilled }
        let maxHold = maxHoldDays(for: p.kind)

        // 买入当日收盘后出现的卖点，次日开盘退出
        var pendingSellKind: TradePointKind? = sellByIndex[entryIndex]
        var j = entryIndex + 1
        while j < candles.count {
            let bar = candles[j]
            let prevClose = candles[j - 1].close
            // 跌停一字板卖不掉：顺延（止损/目标/时间退出都等能卖的那天）
            if isLimitDownLocked(bar: bar, prevClose: prevClose, limitUp: limitUp) {
                j += 1
                continue
            }
            // 卖点退出：信号次日开盘卖出（pending 在上一根收盘后成立）
            if let sellKind = pendingSellKind {
                return close(signal: p, entryIndex: entryIndex, entryPrice: entryPrice,
                             initialRisk: initialRisk, exitIndex: j, rawExit: bar.open,
                             reason: .sellSignal, exitSignalKind: sellKind)
            }
            // 跳空低开破止损：按开盘价卖出
            if bar.open <= p.stopLoss {
                return close(signal: p, entryIndex: entryIndex, entryPrice: entryPrice,
                             initialRisk: initialRisk, exitIndex: j, rawExit: bar.open,
                             reason: .stopLoss, exitSignalKind: nil)
            }
            // 盘中触及止损（与目标同根时先止损，保守口径）
            if bar.low <= p.stopLoss {
                return close(signal: p, entryIndex: entryIndex, entryPrice: entryPrice,
                             initialRisk: initialRisk, exitIndex: j, rawExit: p.stopLoss,
                             reason: .stopLoss, exitSignalKind: nil)
            }
            if bar.high >= p.target {
                return close(signal: p, entryIndex: entryIndex, entryPrice: entryPrice,
                             initialRisk: initialRisk, exitIndex: j, rawExit: p.target,
                             reason: .target, exitSignalKind: nil)
            }
            // 时间退出：持有达到上限，收盘卖出
            if j - entryIndex >= maxHold {
                return close(signal: p, entryIndex: entryIndex, entryPrice: entryPrice,
                             initialRisk: initialRisk, exitIndex: j, rawExit: bar.close,
                             reason: .timeLimit, exitSignalKind: nil)
            }
            // 当日收盘后出现卖点：记下，次日开盘退出
            if let sellKind = sellByIndex[j] {
                pendingSellKind = sellKind
            }
            j += 1
        }

        // 数据结束：最后一根若就是买入日，T+1 卖不掉，记未平仓
        let lastIndex = candles.count - 1
        if lastIndex <= entryIndex { return .open }
        if isLimitDownLocked(bar: candles[lastIndex],
                             prevClose: candles[lastIndex - 1].close, limitUp: limitUp) {
            return .open
        }
        return close(signal: p, entryIndex: entryIndex, entryPrice: entryPrice,
                     initialRisk: initialRisk, exitIndex: lastIndex,
                     rawExit: candles[lastIndex].close,
                     reason: .dataEnd, exitSignalKind: nil)
    }

    /// 跌停一字板近似：收盘贴跌停且全天最高价也贴跌停，视为卖不掉。
    private static func isLimitDownLocked(bar: Candle, prevClose: Double, limitUp: Double) -> Bool {
        guard limitUp > 0, prevClose > 0 else { return false }
        let limitPrice = prevClose * (1 - limitUp)
        return bar.close <= limitPrice * 1.002 && bar.high <= limitPrice * 1.005
    }

    private static func close(signal p: TradePointSignal, entryIndex: Int,
                              entryPrice: Double, initialRisk: Double,
                              exitIndex: Int, rawExit: Double,
                              reason: ExitReason,
                              exitSignalKind: TradePointKind?) -> Outcome {
        let exitPrice = rawExit * (1 - slippageRate)
        let buyCost = entryPrice * (1 + commissionRate)
        let sellProceeds = exitPrice * (1 - commissionRate - stampTaxRate)
        let net = sellProceeds - buyCost
        let trade = Trade(kind: p.kind, signalIndex: p.index,
                          entryIndex: entryIndex, exitIndex: exitIndex,
                          entryPrice: entryPrice, exitPrice: exitPrice,
                          netPerShare: net, rMultiple: net / initialRisk,
                          holdDays: exitIndex - entryIndex,
                          exitReason: reason, exitSignalKind: exitSignalKind)
        return .closed(trade)
    }

    // MARK: 统计

    private static func accumulate(_ segment: inout Segment,
                                   signal p: TradePointSignal, outcome: Outcome) {
        segment.overall.signalCount += 1
        var kindStats = segment.byKind[p.kind] ?? Stats()
        kindStats.signalCount += 1
        switch outcome {
        case .unfilled:
            segment.overall.unfilledCount += 1
            kindStats.unfilledCount += 1
        case .open:
            segment.overall.filledCount += 1
            segment.overall.openCount += 1
            kindStats.filledCount += 1
            kindStats.openCount += 1
        case .closed(let trade):
            segment.overall.filledCount += 1
            kindStats.filledCount += 1
            segment.trades.append(trade)
        }
        segment.byKind[p.kind] = kindStats
    }

    private static func finalize(_ segment: inout Segment) {
        fillDerived(&segment.overall, trades: segment.trades)
        for kind in Array(segment.byKind.keys) {
            var stats = segment.byKind[kind] ?? Stats()
            var kindTrades: [Trade] = []
            for t in segment.trades where t.kind == kind {
                kindTrades.append(t)
            }
            fillDerived(&stats, trades: kindTrades)
            segment.byKind[kind] = stats
        }
    }

    private static func fillDerived(_ stats: inout Stats, trades: [Trade]) {
        guard !trades.isEmpty else { return }
        var wins = 0
        var rSum = 0.0
        var winRSum = 0.0
        var lossRSum = 0.0
        var holdSum = 0
        var sellExits = 0
        for t in trades {
            if t.netPerShare > 0 {
                wins += 1
                winRSum += t.rMultiple
            } else {
                lossRSum += t.rMultiple
            }
            rSum += t.rMultiple
            holdSum += t.holdDays
            if t.exitReason == .sellSignal { sellExits += 1 }
        }
        let n = Double(trades.count)
        stats.winCount = wins
        stats.winRate = Double(wins) / n
        stats.expectancyR = rSum / n
        if lossRSum < 0 {
            stats.profitFactor = winRSum / abs(lossRSum)
        } else if winRSum > 0 {
            stats.profitFactor = .infinity
        } else {
            stats.profitFactor = 0
        }
        stats.avgHoldDays = Double(holdSum) / n
        stats.sellSignalExitCount = sellExits
    }
}
