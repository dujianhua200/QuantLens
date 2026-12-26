import XCTest
@testable import QuantLens

// MARK: - 分时触发引擎 / 日内支撑 / 交易时段 / 买卖点记录

final class IntradaySignalsTests: XCTestCase {

    // MARK: 分时触发

    func testDipToAverageTrigger() {
        // 前 20 分钟横在均价线上，随后跌破均价至 9.97（浅破 0.3%）又收回 10.05
        var rows: [(price: Double, avg: Double, volume: Double)] = []
        rows += Array(repeating: (10.00, 10.00, 100), count: 20)
        rows += [(9.98, 10.00, 80), (9.97, 10.00, 70), (9.97, 10.00, 70),
                 (9.99, 10.00, 90), (10.01, 10.00, 100)]
        rows += [(10.02, 10.00, 100), (10.03, 10.00, 100), (10.04, 10.00, 100),
                 (10.04, 10.00, 100), (10.05, 10.00, 100)]
        let data = Fixtures.intradayData(rows, prevClose: 10.00)

        let triggers = IntradaySignals.evaluate(intraday: data)
        XCTAssertEqual(triggers.count, 1)
        let t = triggers[0]
        XCTAssertEqual(t.kind, .dipToAverage)
        XCTAssertEqual(t.direction, .buy)
        XCTAssertEqual(t.price, 10.05, accuracy: 1e-9)
        // 踩点缩量（70 < 均量 97 × 0.8）加成 8 分：65 + 8
        XCTAssertEqual(t.strength, 73, accuracy: 0.01)
        XCTAssertTrue(t.reason.contains("回踩均价线"))
    }

    func testBreakoutHighTrigger() {
        // 20 分钟横盘后放量（300 vs 均量 140）连创新高至 10.20
        var rows: [(price: Double, avg: Double, volume: Double)] = []
        rows += Array(repeating: (10.00, 10.00, 100), count: 20)
        rows += [(10.05, 10.00, 300), (10.08, 10.00, 300), (10.12, 10.00, 300),
                 (10.15, 10.00, 300), (10.20, 10.00, 300)]
        let data = Fixtures.intradayData(rows, prevClose: 10.00)

        let triggers = IntradaySignals.evaluate(intraday: data)
        // 突破 + 量比异动同时成立，按强度降序，突破在前
        XCTAssertEqual(triggers.count, 2)
        XCTAssertEqual(triggers[0].kind, .breakoutHigh)
        XCTAssertEqual(triggers[0].direction, .buy)
        XCTAssertGreaterThanOrEqual(triggers[0].strength, triggers[1].strength)
        XCTAssertTrue(triggers[0].reason.contains("突破日内高点"))
        XCTAssertEqual(triggers[1].kind, .volumeSurge)
    }

    func testVolumeSurgeWithoutBreakout() {
        // 早盘高点 10.50，之后回落横盘，尾段放量拉升至 10.30（未创新高）。
        // 均价线全程低于价格，排除“回踩”触发，只测放量上攻。
        var rows: [(price: Double, avg: Double, volume: Double)] = []
        rows += Array(repeating: (10.50, 9.95, 100), count: 5)
        rows += Array(repeating: (10.00, 9.95, 100), count: 15)
        rows += [(10.10, 9.95, 300), (10.15, 9.95, 300), (10.20, 9.95, 300),
                 (10.25, 9.95, 300), (10.30, 9.95, 300)]
        let data = Fixtures.intradayData(rows, prevClose: 10.00)

        let triggers = IntradaySignals.evaluate(intraday: data)
        XCTAssertEqual(triggers.count, 1)
        XCTAssertEqual(triggers[0].kind, .volumeSurge)
        XCTAssertEqual(triggers[0].direction, .buy)
        XCTAssertTrue(triggers[0].reason.contains("放量上攻"))
    }

    func testBelowAverageWeakTrigger() {
        // 价格从均价线一路阴跌至 9.80，全程量能平平（排除跌破新低的量比条件）
        var rows: [(price: Double, avg: Double, volume: Double)] = []
        rows += Array(repeating: (10.00, 10.00, 100), count: 10)
        for i in 10..<30 {
            rows.append((10.00 - 0.01 * Double(i - 9), 10.00, 100))
        }
        let data = Fixtures.intradayData(rows, prevClose: 10.00)

        let triggers = IntradaySignals.evaluate(intraday: data)
        XCTAssertEqual(triggers.count, 1)
        XCTAssertEqual(triggers[0].kind, .belowAverageWeak)
        XCTAssertEqual(triggers[0].direction, .sell)
    }

    func testStalledHighTrigger() {
        // 日内高位 94% 分位横盘，尾段放量但 10 分钟几乎没涨
        var rows: [(price: Double, avg: Double, volume: Double)] = []
        rows += Array(repeating: (10.00, 10.40, 100), count: 5)
        rows += Array(repeating: (10.50, 10.40, 100), count: 5)
        rows += Array(repeating: (10.46, 10.40, 100), count: 15)
        rows += Array(repeating: (10.47, 10.40, 300), count: 5)
        let data = Fixtures.intradayData(rows, prevClose: 10.00)

        let triggers = IntradaySignals.evaluate(intraday: data)
        XCTAssertEqual(triggers.count, 1)
        XCTAssertEqual(triggers[0].kind, .stalledHigh)
        XCTAssertEqual(triggers[0].direction, .sell)
    }

    func testBreakdownLowTrigger() {
        // 横盘后放量连创新低至 9.75（均价线下不足 8 根，排除弱势触发）
        var rows: [(price: Double, avg: Double, volume: Double)] = []
        rows += Array(repeating: (10.00, 10.00, 100), count: 20)
        rows += [(9.95, 10.00, 250), (9.90, 10.00, 250), (9.85, 10.00, 250),
                 (9.80, 10.00, 250), (9.75, 10.00, 250)]
        let data = Fixtures.intradayData(rows, prevClose: 10.00)

        let triggers = IntradaySignals.evaluate(intraday: data)
        XCTAssertEqual(triggers.count, 1)
        XCTAssertEqual(triggers[0].kind, .breakdownLow)
        XCTAssertEqual(triggers[0].direction, .sell)
    }

    func testDegradedInputsReturnNoTriggers() {
        // 点数不足
        let short = Fixtures.intradayData(Array(repeating: (10.0, 10.0, 100.0), count: 5),
                                          prevClose: 10.0)
        XCTAssertTrue(IntradaySignals.evaluate(intraday: short).isEmpty)

        // 空序列
        let empty = Fixtures.intradayData([], prevClose: 10.0)
        XCTAssertTrue(IntradaySignals.evaluate(intraday: empty).isEmpty)

        // 昨收缺失
        let noPrev = Fixtures.intradayData(Array(repeating: (10.0, 10.0, 100.0), count: 20),
                                           prevClose: 0)
        XCTAssertTrue(IntradaySignals.evaluate(intraday: noPrev).isEmpty)

        // 均价线缺失
        let noAvg = Fixtures.intradayData(Array(repeating: (10.0, 0.0, 100.0), count: 20),
                                          prevClose: 10.0)
        XCTAssertTrue(IntradaySignals.evaluate(intraday: noAvg).isEmpty)

        // 平稳横盘：无任何触发
        let flat = Fixtures.intradayData(Array(repeating: (10.0, 10.0, 100.0), count: 30),
                                         prevClose: 10.0)
        XCTAssertTrue(IntradaySignals.evaluate(intraday: flat).isEmpty)
    }

    // MARK: 日内支撑压力

    private func levelsData(lastPrice: Double, lastAvg: Double) -> IntradayData {
        var points: [IntradayPoint] = []
        for i in 0..<15 {
            points.append(Fixtures.intradayPoint(minute: i, price: 10.10, avg: 10.10, volume: 100))
        }
        points.append(Fixtures.intradayPoint(minute: 15, price: lastPrice, avg: lastAvg, volume: 100))
        return IntradayData(security: Fixtures.security, previousClose: 10.00, points: points,
                            dayHigh: 10.50, dayLow: 9.80, updatedAt: Fixtures.baseDate)
    }

    func testIntradayLevelsAboveAverage() {
        // 现价 10.20 在均价线上方：支撑取最高的 10.10（均价线），压力取最低的 10.40（日线压力）
        let levels = IntradayLevels.compute(intraday: levelsData(lastPrice: 10.20, lastAvg: 10.10),
                                            dailySupport: 9.90, dailyResistance: 10.40)
        XCTAssertEqual(levels.support ?? 0, 10.10, accuracy: 1e-9)
        XCTAssertEqual(levels.supportSource, "均价线")
        XCTAssertEqual(levels.distanceToSupportPct ?? 0, 0.9804, accuracy: 0.01)
        XCTAssertEqual(levels.resistance ?? 0, 10.40, accuracy: 1e-9)
        XCTAssertEqual(levels.resistanceSource, "日线压力")
        XCTAssertEqual(levels.distanceToResistancePct ?? 0, 1.9608, accuracy: 0.01)
    }

    func testIntradayLevelsBelowAverage() {
        // 现价 10.05 在均价线下方：均价线转为压力，支撑取昨日收盘 10.00
        let levels = IntradayLevels.compute(intraday: levelsData(lastPrice: 10.05, lastAvg: 10.10),
                                            dailySupport: 9.90, dailyResistance: 10.40)
        XCTAssertEqual(levels.support ?? 0, 10.00, accuracy: 1e-9)
        XCTAssertEqual(levels.supportSource, "昨日收盘")
        XCTAssertEqual(levels.resistance ?? 0, 10.10, accuracy: 1e-9)
        XCTAssertEqual(levels.resistanceSource, "均价线")
    }

    func testIntradayLevelsEmpty() {
        let empty = IntradayData(security: Fixtures.security, previousClose: 10.00, points: [],
                                 dayHigh: 0, dayLow: 0, updatedAt: Fixtures.baseDate)
        let levels = IntradayLevels.compute(intraday: empty, dailySupport: nil, dailyResistance: nil)
        XCTAssertNil(levels.support)
        XCTAssertNil(levels.resistance)
    }

    // MARK: 交易时段（2026-11-17 为周二，11-15 为周日，11-14 为周六）

    func testTradingHoursAStock() {
        let zone = "Asia/Shanghai"
        XCTAssertTrue(TradingHours.isTrading(market: .sh, at: Fixtures.dateInZone("2026-11-17 10:00", timeZoneID: zone)))
        XCTAssertTrue(TradingHours.isTrading(market: .sh, at: Fixtures.dateInZone("2026-11-17 09:30", timeZoneID: zone)))
        XCTAssertTrue(TradingHours.isTrading(market: .sh, at: Fixtures.dateInZone("2026-11-17 11:29", timeZoneID: zone)))
        XCTAssertFalse(TradingHours.isTrading(market: .sh, at: Fixtures.dateInZone("2026-11-17 11:30", timeZoneID: zone)))
        XCTAssertFalse(TradingHours.isTrading(market: .sh, at: Fixtures.dateInZone("2026-11-17 12:00", timeZoneID: zone)))
        XCTAssertFalse(TradingHours.isTrading(market: .sh, at: Fixtures.dateInZone("2026-11-17 09:15", timeZoneID: zone)))
        XCTAssertTrue(TradingHours.isTrading(market: .sh, at: Fixtures.dateInZone("2026-11-17 13:00", timeZoneID: zone)))
        XCTAssertTrue(TradingHours.isTrading(market: .sh, at: Fixtures.dateInZone("2026-11-17 14:59", timeZoneID: zone)))
        XCTAssertFalse(TradingHours.isTrading(market: .sh, at: Fixtures.dateInZone("2026-11-17 15:00", timeZoneID: zone)))
        XCTAssertFalse(TradingHours.isTrading(market: .sz, at: Fixtures.dateInZone("2026-11-15 10:00", timeZoneID: zone)))
        XCTAssertFalse(TradingHours.isTrading(market: .bj, at: Fixtures.dateInZone("2026-11-14 10:00", timeZoneID: zone)))
        XCTAssertTrue(TradingHours.isTrading(market: .index, at: Fixtures.dateInZone("2026-11-17 10:00", timeZoneID: zone)))
        XCTAssertTrue(TradingHours.isAStockTrading(at: Fixtures.dateInZone("2026-11-17 10:00", timeZoneID: zone)))
    }

    func testTradingHoursHKAndUS() {
        XCTAssertTrue(TradingHours.isTrading(market: .hk, at: Fixtures.dateInZone("2026-11-17 11:45", timeZoneID: "Asia/Shanghai")))
        XCTAssertFalse(TradingHours.isTrading(market: .hk, at: Fixtures.dateInZone("2026-11-17 12:30", timeZoneID: "Asia/Shanghai")))
        XCTAssertTrue(TradingHours.isTrading(market: .hk, at: Fixtures.dateInZone("2026-11-17 15:30", timeZoneID: "Asia/Shanghai")))

        let ny = "America/New_York"
        XCTAssertTrue(TradingHours.isTrading(market: .us, at: Fixtures.dateInZone("2026-11-16 10:00", timeZoneID: ny)))
        XCTAssertFalse(TradingHours.isTrading(market: .us, at: Fixtures.dateInZone("2026-11-16 09:00", timeZoneID: ny)))
        XCTAssertFalse(TradingHours.isTrading(market: .us, at: Fixtures.dateInZone("2026-11-16 16:00", timeZoneID: ny)))
        XCTAssertFalse(TradingHours.isTrading(market: .us, at: Fixtures.dateInZone("2026-11-15 10:00", timeZoneID: ny)))
    }

    // MARK: 买卖点记录

    func testTradePointFromTrigger() {
        let trigger = IntradayTrigger(kind: .dipToAverage, direction: .buy, price: 10.05,
                                      time: Fixtures.baseDate, index: 5, strength: 73,
                                      reason: "回踩均价线不破")
        let p = TradePoint.from(trigger: trigger)
        XCTAssertEqual(p.direction, .buy)
        XCTAssertEqual(p.kindLabel, "回踩均价")
        XCTAssertEqual(p.source, .intraday)
        XCTAssertEqual(p.score, 73)
    }

    func testDailyPointsFromEngineOnly() {
        // 旧评分穿越标记已废弃：dailyPoints 只转译新引擎买卖点，
        // 引擎无输出时返回空，不回落旧标记。
        let ctx = Fixtures.context(candles: Fixtures.sideways(count: 20))
        let empty = Analysis(context: ctx, signals: [], summary: "", eval: BarEvaluation())
        XCTAssertTrue(TradePoint.dailyPoints(from: empty).isEmpty)

        var points: [TradePointSignal] = []
        for i in 0..<8 {
            points.append(TradePointSignal(
                kind: .rangeBreakout, index: i, date: Fixtures.date(days: i),
                price: 10, strength: 70, reason: "r", stopLoss: 9.5, target: 10.8, atr: 0.2))
        }
        var analysis = Analysis(context: ctx, signals: [], summary: "", eval: BarEvaluation())
        analysis.tradePoints = points
        let daily = TradePoint.dailyPoints(from: analysis)
        XCTAssertEqual(daily.count, 6)
        XCTAssertEqual(daily[0].date, Fixtures.date(days: 7))
        XCTAssertEqual(daily[5].date, Fixtures.date(days: 2))
        XCTAssertEqual(daily[0].stopLoss, 9.5)
    }

    // MARK: ORB 隔夜版

    /// 构造指定时钟的分时数据：rows 为 (分钟偏移自 9:30, 价格, 均价, 量)。
    private func orbData(_ rows: [(offset: Int, price: Double, avg: Double, volume: Double)],
                         prevClose: Double = 10.0) -> IntradayData {
        let open = Fixtures.dateInZone("2026-11-17 09:30", timeZoneID: "Asia/Shanghai")
        var points: [IntradayPoint] = []
        for row in rows {
            let time = open.addingTimeInterval(TimeInterval(row.offset) * 60)
            points.append(IntradayPoint(time: time, price: row.price, avgPrice: row.avg,
                                        volume: row.volume, cumVolume: 0, cumAmount: 0))
        }
        let prices = points.map(\.price)
        return IntradayData(security: Fixtures.security, previousClose: prevClose,
                            points: points, dayHigh: prices.max() ?? 0,
                            dayLow: prices.min() ?? 0, updatedAt: open)
    }

    /// 开盘区间 9:30–9:59：价格在 10.00–10.10 之间，均价 10.05，量 1000。
    private func orbRangeRows(high: Double = 10.10, low: Double = 10.00)
        -> [(offset: Int, price: Double, avg: Double, volume: Double)] {
        var rows: [(offset: Int, price: Double, avg: Double, volume: Double)] = []
        for i in 0..<30 {
            let price = i % 2 == 0 ? low : high
            rows.append((offset: i, price: price, avg: 10.05, volume: 1000))
        }
        return rows
    }

    private func hasORB(_ triggers: [IntradayTrigger]) -> Bool {
        for t in triggers where t.kind == .orbBreakout { return true }
        return false
    }

    func testORBTrigger() {
        var rows = orbRangeRows()
        // 10:00–10:04 连续站上区间高点 10.10，放量 3 倍，在均价线上方
        for i in 30..<35 {
            rows.append((offset: i, price: 10.15, avg: 10.06, volume: 3000))
        }
        let triggers = IntradaySignals.evaluate(intraday: orbData(rows))
        XCTAssertTrue(hasORB(triggers))
        for t in triggers where t.kind == .orbBreakout {
            XCTAssertEqual(t.direction, .buy)
            XCTAssertTrue(t.reason.contains("T+1"))
        }
    }

    func testORBFilters() {
        // 量能不足：突破段量与区间相同，量比约 1
        var lowVol = orbRangeRows()
        for i in 30..<35 {
            lowVol.append((offset: i, price: 10.15, avg: 10.06, volume: 1000))
        }
        XCTAssertFalse(hasORB(IntradaySignals.evaluate(intraday: orbData(lowVol))))

        // 均价线下方：价格站上区间但低于 VWAP
        var belowVWAP = orbRangeRows()
        for i in 30..<35 {
            belowVWAP.append((offset: i, price: 10.15, avg: 10.20, volume: 3000))
        }
        XCTAssertFalse(hasORB(IntradaySignals.evaluate(intraday: orbData(belowVWAP))))

        // 11:00 后不新开：横盘到 11:00 再突破
        var late = orbRangeRows()
        for i in 30..<90 {
            late.append((offset: i, price: 10.05, avg: 10.05, volume: 1000))
        }
        for i in 90..<95 {
            late.append((offset: i, price: 10.15, avg: 10.06, volume: 3000))
        }
        XCTAssertFalse(hasORB(IntradaySignals.evaluate(intraday: orbData(late))))

        // 第二次突破不报：站稳后跌回区间，再突破
        var second = orbRangeRows()
        for i in 30..<35 {
            second.append((offset: i, price: 10.15, avg: 10.06, volume: 3000))
        }
        for i in 35..<40 {
            second.append((offset: i, price: 10.05, avg: 10.06, volume: 1000))
        }
        for i in 40..<45 {
            second.append((offset: i, price: 10.16, avg: 10.07, volume: 3000))
        }
        XCTAssertFalse(hasORB(IntradaySignals.evaluate(intraday: orbData(second))))
    }

    func testORBRangeWidthFilter() {
        // 区间过宽（10.00–10.50，占价比约 4.9%）：无 ATR 时跳过
        var wide = orbRangeRows(high: 10.50, low: 10.00)
        for i in 30..<35 {
            wide.append((offset: i, price: 10.55, avg: 10.30, volume: 3000))
        }
        XCTAssertFalse(hasORB(IntradaySignals.evaluate(intraday: orbData(wide))))
        // 给日线 ATR 0.5：区间宽 0.5 在 0.3~1.5×ATR 内，触发
        let withATR = IntradaySignals.evaluate(intraday: orbData(wide), dailyATR: 0.5)
        XCTAssertTrue(hasORB(withATR))

        // 区间过窄（10.00–10.02，占价比约 0.2%）：跳过
        var narrow = orbRangeRows(high: 10.02, low: 10.00)
        for i in 30..<35 {
            narrow.append((offset: i, price: 10.06, avg: 10.02, volume: 3000))
        }
        XCTAssertFalse(hasORB(IntradaySignals.evaluate(intraday: orbData(narrow))))
    }

    // MARK: 榜单条目

    func testBuyPointEntryIdentityAndFreshness() {
        let trigger = IntradayTrigger(kind: .dipToAverage, direction: .buy, price: 10.05,
                                      time: Date(), index: 5, strength: 73, reason: "r")
        var entry = BuyPointEntry(security: Fixtures.security, price: 10.05, changePct: 0.5,
                                  trigger: trigger, firstSeenAt: Date(), support: 10.0,
                                  resistance: 10.4, distanceToSupportPct: 0.5,
                                  dailyGrade: .buy, opportunityScore: 55)
        XCTAssertEqual(entry.id, "sh.600519|dipToAverage")
        XCTAssertTrue(entry.isNew)
        entry.firstSeenAt = Date().addingTimeInterval(-601)
        XCTAssertFalse(entry.isNew)
    }
}
