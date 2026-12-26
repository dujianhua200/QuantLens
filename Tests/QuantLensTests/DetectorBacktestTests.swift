// DetectorBacktestTests.swift
// 检测器 Walk-forward 回测与仓位计算测试：合成 K 线，不联网。

import Foundation
import Testing
@testable import QuantLens

private func btCandle(day: Int, open: Double, high: Double, low: Double,
                      close: Double, volume: Double = 1000) -> Candle {
    Fixtures.candle(day: day, open: open, high: high, low: low, close: close, volume: volume)
}

/// B2 平台突破夹具：55 根箱体 + 第 56 根（下标 55）放量突破收 10.9。
private func breakoutCandles() -> [Candle] {
    var all: [Candle] = []
    for i in 0..<30 {
        all.append(btCandle(day: i + 1, open: 10.0, high: 10.05, low: 9.95, close: 10.0))
    }
    for i in 0..<25 {
        let c = 10.0 + 0.1 * Double(i % 5)
        let vol = i >= 20 ? 500.0 : 1000.0
        all.append(btCandle(day: 31 + i, open: c, high: c + 0.04, low: c - 0.04,
                            close: c, volume: vol))
    }
    all.append(btCandle(day: 56, open: 10.5, high: 11.0, low: 10.4, close: 10.9, volume: 2500))
    return all
}

private func breakoutTrade(in result: DetectorBacktest.Result) -> DetectorBacktest.Trade? {
    let all = result.inSample.trades + result.outOfSample.trades
    for t in all where t.kind == .rangeBreakout && t.signalIndex == 55 {
        return t
    }
    return nil
}

struct DetectorBacktestTests {

    @Test("回测：次日开盘买入、目标退出，成本按假设扣除，T+1 不当日卖")
    func targetExitWithCosts() {
        var candles = breakoutCandles()
        // 买入日（下标 56）：盘中低点深破止损区，T+1 当日不能卖
        candles.append(btCandle(day: 57, open: 10.95, high: 11.0, low: 10.0, close: 10.98))
        // 次日冲过目标位
        candles.append(btCandle(day: 58, open: 11.0, high: 11.6, low: 10.95, close: 11.5))
        let result = DetectorBacktest.run(candles: candles, security: Fixtures.security,
                                          limitUp: 0.10)
        let trade = breakoutTrade(in: result)
        #expect(trade != nil)
        guard let trade else { return }
        #expect(trade.entryIndex == 56)
        #expect(trade.exitIndex == 57)
        #expect(trade.holdDays == 1)
        #expect(trade.exitReason == .target)
        // 买入价含单边滑点 0.1%
        #expect(abs(trade.entryPrice - 10.95 * 1.001) < 1e-9)
        // 净收益 = 卖出价×(1−佣金−印花税) − 买入价×(1+佣金)
        let expectedNet = trade.exitPrice * (1 - 0.00025 - 0.0005)
            - trade.entryPrice * (1 + 0.00025)
        #expect(abs(trade.netPerShare - expectedNet) < 1e-9)
        #expect(trade.netPerShare > 0)
        #expect(trade.rMultiple > 0)
        // 全部成交笔都满足 T+1：退出下标严格大于买入下标
        for t in result.inSample.trades + result.outOfSample.trades {
            #expect(t.exitIndex > t.entryIndex)
        }
    }

    @Test("回测：次日开盘涨停买不到，记未成交")
    func limitUpOpenUnfilled() {
        var candles = breakoutCandles()
        // 信号日收 10.9，次日开盘 11.99 = 涨停价
        candles.append(btCandle(day: 57, open: 11.99, high: 11.99, low: 11.99, close: 11.99))
        candles.append(btCandle(day: 58, open: 12.0, high: 12.2, low: 11.8, close: 12.1))
        let result = DetectorBacktest.run(candles: candles, security: Fixtures.security,
                                          limitUp: 0.10)
        #expect(breakoutTrade(in: result) == nil)
        let inStats = result.inSample.byKind[.rangeBreakout]
        let outStats = result.outOfSample.byKind[.rangeBreakout]
        let unfilled = (inStats?.unfilledCount ?? 0) + (outStats?.unfilledCount ?? 0)
        #expect(unfilled >= 1)
    }

    @Test("回测：跌停一字板卖不掉顺延，次日跳空破止损按开盘卖出")
    func limitDownDeferThenStop() {
        var candles = breakoutCandles()
        candles.append(btCandle(day: 57, open: 10.95, high: 11.0, low: 10.9, close: 10.9))
        // 跌停一字板：昨收 10.9，跌停价 9.81，全天贴跌停
        candles.append(btCandle(day: 58, open: 9.81, high: 9.81, low: 9.81, close: 9.81))
        // 次日低开 9.7（已破止损），按开盘价卖出
        candles.append(btCandle(day: 59, open: 9.7, high: 9.75, low: 9.6, close: 9.65))
        let result = DetectorBacktest.run(candles: candles, security: Fixtures.security,
                                          limitUp: 0.10)
        let trade = breakoutTrade(in: result)
        #expect(trade != nil)
        guard let trade else { return }
        #expect(trade.exitIndex == 58)
        #expect(trade.exitReason == .stopLoss)
        #expect(abs(trade.exitPrice - 9.7 * 0.999) < 1e-9)
        #expect(trade.netPerShare < 0)
    }

    @Test("回测：70/30 样本内外切分，成交笔按信号位置归段")
    func walkForwardSplit() {
        var candles = breakoutCandles()
        candles.append(btCandle(day: 57, open: 10.95, high: 11.0, low: 10.9, close: 10.98))
        candles.append(btCandle(day: 58, open: 11.0, high: 11.6, low: 10.95, close: 11.5))
        // 补到 100 根：切分下标 70，B2 信号在 55，属样本内
        for i in 0..<42 {
            candles.append(btCandle(day: 59 + i, open: 11.5, high: 11.55, low: 11.45, close: 11.5))
        }
        #expect(candles.count == 100)
        let result = DetectorBacktest.run(candles: candles, security: Fixtures.security,
                                          limitUp: 0.10)
        #expect(result.splitIndex == 70)
        for t in result.inSample.trades {
            #expect(t.signalIndex < 70)
        }
        for t in result.outOfSample.trades {
            #expect(t.signalIndex >= 70)
        }
        let inB2 = result.inSample.byKind[.rangeBreakout]
        #expect((inB2?.signalCount ?? 0) >= 1)
        #expect((inB2?.filledCount ?? 0) >= 1)
        // 总体信号数 = 两段之和
        let total = result.inSample.overall.signalCount
            + result.outOfSample.overall.signalCount
        #expect(total >= 1)
    }

    @Test("回测：K 线不足 40 根返回空结果不崩溃")
    func insufficientCandles() {
        let candles = Fixtures.sideways(count: 20)
        let result = DetectorBacktest.run(candles: candles, security: Fixtures.security,
                                          limitUp: 0.10)
        #expect(result.inSample.overall.signalCount == 0)
        #expect(result.outOfSample.overall.signalCount == 0)
    }
}

struct PositionSizerTests {

    @Test("仓位：固定分数整手取整与金额/风险额")
    func basicSizing() {
        // 资金 10 万、风险 1% → 预算 1000；入场 10、止损 9.5 → 2000 股
        let r = PositionSizer.size(capital: 100_000, riskFraction: 0.01,
                                   entry: 10, stop: 9.5, regime: .green)
        #expect(r.shares == 2000)
        #expect(r.amount == 20_000)
        #expect(r.riskAmount == 1000)
        // 向下取整到整手：1000 / 0.3 = 3333 → 3300
        let r2 = PositionSizer.size(capital: 100_000, riskFraction: 0.01,
                                    entry: 10, stop: 9.7, regime: .green)
        #expect(r2.shares == 3300)
    }

    @Test("仓位：AMBER 减半、RED 不计算")
    func regimeScaling() {
        let amber = PositionSizer.size(capital: 100_000, riskFraction: 0.01,
                                       entry: 10, stop: 9.5, regime: .amber)
        #expect(amber.shares == 1000)
        let red = PositionSizer.size(capital: 100_000, riskFraction: 0.01,
                                     entry: 10, stop: 9.5, regime: .red)
        #expect(red.shares == 0)
        #expect(red.reason.contains("RED"))
    }

    @Test("仓位：边界返回 0 并给原因")
    func boundaries() {
        // 止损不低于入场
        let badStop = PositionSizer.size(capital: 100_000, riskFraction: 0.01,
                                         entry: 10, stop: 10, regime: .green)
        #expect(badStop.shares == 0)
        #expect(!badStop.reason.isEmpty)
        // 资金不足一手
        let poor = PositionSizer.size(capital: 500, riskFraction: 0.01,
                                      entry: 10, stop: 9.5, regime: .green)
        #expect(poor.shares == 0)
        #expect(poor.reason.contains("不足一手"))
        // 风险预算不足一手
        let tiny = PositionSizer.size(capital: 100_000, riskFraction: 0.0001,
                                      entry: 10, stop: 9.5, regime: .green)
        #expect(tiny.shares == 0)
        // 资金上限封顶：预算够买 3000 股，资金只够 1500 股
        let capped = PositionSizer.size(capital: 15_000, riskFraction: 0.10,
                                        entry: 10, stop: 9.5, regime: .green)
        #expect(capped.shares == 1500)
        #expect(capped.amount == 15_000)
    }
}
