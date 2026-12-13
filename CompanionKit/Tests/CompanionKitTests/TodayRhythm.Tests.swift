import Testing
import Foundation
@testable import CompanionKit

@Suite("今日节奏卡 A7")
struct TodayRhythmTests {

    private func snapshot(
        wifi: String? = nil,
        audioRoute: String? = nil,
        deviceName: String? = nil,
        dnd: Bool = false,
        alarm: String? = nil,
        earlyRise: Bool = false,
        battery: Int? = nil,
        lowBattery: Bool = false
    ) -> SystemContextSnapshot {
        SystemContextSnapshot(
            wifiAnchor: wifi,
            audioRoute: audioRoute,
            audioDeviceName: deviceName,
            dndActive: dnd,
            nextAlarmHourBucket: alarm,
            nextAlarmIsEarlyRise: earlyRise,
            batteryPercent: battery,
            lowBatteryAlert: lowBattery
        )
    }

    @Test func 空上下文没有条目() {
        #expect(TodayRhythmPlanner.buildItems(roleName: "小满", systemContext: .none).isEmpty)
    }

    @Test func 关信号时一律不产出() {
        let items = TodayRhythmPlanner.buildItems(
            roleName: "小满",
            systemContext: snapshot(wifi: "home", battery: 9, lowBattery: true),
            signalsEnabled: false
        )
        #expect(items.isEmpty)
    }

    @Test func 家与公司WiFi文案() {
        let home = TodayRhythmPlanner.buildItems(roleName: "小满", systemContext: snapshot(wifi: "home"))
        #expect(home.count == 1)
        #expect(home[0].key == "sys:wifi_home")
        #expect(home[0].kind == .wifiAnchor)
        #expect(home[0].title == "已连上家里的 Wi-Fi")
        #expect(home[0].subtitle == "晚安与居家守护已就绪，小满 知道你平安在家")
        let work = TodayRhythmPlanner.buildItems(roleName: "", systemContext: snapshot(wifi: "work"))
        #expect(work[0].title == "已在公司 / 学习空间")
    }

    @Test func 车机优先于耳机() {
        let car = TodayRhythmPlanner.buildItems(
            roleName: "伙伴",
            systemContext: snapshot(audioRoute: "car_audio", deviceName: "CarPlay")
        )
        #expect(car.map(\.key) == ["sys:car_quiet"])
        #expect(car[0].isWarmAccent)
        let headphones = TodayRhythmPlanner.buildItems(
            roleName: "小满",
            systemContext: snapshot(audioRoute: "headphones", deviceName: "AirPods Pro")
        )
        #expect(headphones[0].key == "sys:headphones")
        #expect(headphones[0].title == "已连接 AirPods Pro")
        #expect(headphones[0].subtitle == "戴上耳机的时候，小满 陪你慢慢听")
    }

    @Test func 耳机无名时回落蓝牙耳机() {
        let items = TodayRhythmPlanner.buildItems(
            roleName: " ", systemContext: snapshot(audioRoute: "headphones", deviceName: "  ")
        )
        #expect(items[0].title == "已连接 蓝牙耳机")
        #expect(items[0].subtitle.contains("伙伴"))
    }

    @Test func 勿扰与早起闹钟文案() {
        let dnd = TodayRhythmPlanner.buildItems(roleName: "小满", systemContext: snapshot(dnd: true))
        #expect(dnd[0].key == "sys:dnd")
        #expect(dnd[0].title == "手机勿扰安静中")
        let alarm = TodayRhythmPlanner.buildItems(
            roleName: "小满", systemContext: snapshot(alarm: "7:00", earlyRise: true)
        )
        #expect(alarm[0].title == "明天设了早起闹钟（7:00）")
        #expect(alarm[0].subtitle == "今晚记得早点休息，养足精神")
        let noBucket = TodayRhythmPlanner.buildItems(
            roleName: "小满", systemContext: snapshot(earlyRise: true)
        )
        #expect(noBucket.isEmpty)
    }

    @Test func 低电量文案与百分比() {
        let pct = TodayRhythmPlanner.buildItems(
            roleName: "小满", systemContext: snapshot(battery: 12, lowBattery: true)
        )
        #expect(pct[0].title == "手机电量 12%")
        #expect(pct[0].subtitle == "记得给手机充会儿电，别突然失联啦")
        let unknown = TodayRhythmPlanner.buildItems(
            roleName: "小满", systemContext: snapshot(lowBattery: true)
        )
        #expect(unknown[0].title == "手机电量 偏低")
    }

    @Test func 条目上限四条() {
        let items = TodayRhythmPlanner.buildItems(
            roleName: "小满",
            systemContext: snapshot(
                wifi: "home", audioRoute: "headphones", deviceName: "耳机",
                dnd: true, alarm: "6:30", earlyRise: true, battery: 5, lowBattery: true
            )
        )
        #expect(items.count == TodayRhythmPlanner.maxItems)
        #expect(items.map(\.key) == ["sys:wifi_home", "sys:headphones", "sys:dnd", "sys:early_alarm"])
    }

    @Test func 已关闭的条目不产出() {
        let items = TodayRhythmPlanner.buildItems(
            roleName: "小满",
            systemContext: snapshot(wifi: "home", battery: 10, lowBattery: true),
            dismissedKeys: ["sys:wifi_home"]
        )
        #expect(items.map(\.key) == ["sys:low_battery"])
    }

    @Test func 单行折叠文案三态() {
        #expect(TodayRhythmPlanner.collapsedCopy(stealthActive: true, signalsConfigured: true)
            == "隐身守护中 · 已暂停位置同步")
        #expect(TodayRhythmPlanner.collapsedCopy(stealthActive: false, signalsConfigured: true)
            == "今日默契 · 轻声守护中")
        #expect(TodayRhythmPlanner.collapsedCopy(stealthActive: false, signalsConfigured: false)
            == "今日默契 · 可按需开启外卖/取餐码与家 Wi-Fi 感知")
        #expect(SystemContextSnapshot.unavailableSignalsNote.contains("Wi-Fi"))
    }
}
