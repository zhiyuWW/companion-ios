import Testing
@testable import CompanionKit

/// M19 图标切换纯逻辑：名称校验 / 当前值解析 / 不可用回退 / 中文文案。
/// 全部打生产实现（CompanionKit/System/AppIconCatalog.swift），不复制算法。
struct AppIconSwitchCoordinatorTests {
    private let coordinator = AppIconSwitchCoordinator()

    @Test func validatesEachAlternateNameBackToPreset() {
        #expect(coordinator.icon(forAlternateName: "AppIcon-WarmPaper") == .warmPaper)
        #expect(coordinator.icon(forAlternateName: "AppIcon-Starlight") == .starlight)
        #expect(coordinator.icon(forAlternateName: "AppIcon-Blossom") == .blossom)
        #expect(coordinator.icon(forAlternateName: "AppIcon-Terracotta") == .terracotta)
        #expect(coordinator.icon(forAlternateName: "AppIcon-Minimal") == .minimal)
        #expect(coordinator.icon(forAlternateName: "AppIcon-StarlightGlow") == .starlightGlow)
        #expect(coordinator.icon(forAlternateName: "AppIcon-ClassicCompanion") == .classicCompanion)
        #expect(coordinator.icon(forAlternateName: "AppIcon-KazusaCompanion") == .kazusaCompanion)
    }

    @Test func primaryIconAndUnknownNamesAreNotValidated() {
        #expect(coordinator.icon(forAlternateName: nil) == nil)
        #expect(coordinator.icon(forAlternateName: "") == nil)
        #expect(coordinator.icon(forAlternateName: "AppIcon-NoSuchIcon") == nil)
        #expect(coordinator.icon(forAlternateName: "AppIcon-") == nil)
    }

    @Test func resolveCurrentPrefersSystemValueOverStored() {
        #expect(
            coordinator.resolveCurrent(
                alternateIconName: "AppIcon-Blossom",
                stored: AppIconSelection(icon: .terracotta)
            ) == .blossom
        )
    }

    @Test func resolveCurrentFallsBackToStoredWhenSystemValueUnknown() {
        #expect(
            coordinator.resolveCurrent(
                alternateIconName: "AppIcon-Legacy",
                stored: AppIconSelection(icon: .minimal)
            ) == .minimal
        )
        #expect(
            coordinator.resolveCurrent(
                alternateIconName: nil,
                stored: AppIconSelection(icon: .kazusaCompanion)
            ) == .kazusaCompanion
        )
    }

    @Test func resolveCurrentFallsBackToDefaultWhenNothingKnown() {
        #expect(coordinator.resolveCurrent(alternateIconName: nil, stored: nil) == .botanical)
        #expect(
            coordinator.resolveCurrent(alternateIconName: "AppIcon-Legacy", stored: nil) == .botanical
        )
    }

    @Test func unsupportedSystemNeverAttemptsSwitch() {
        let outcome = coordinator.outcome(
            current: .botanical, target: .warmPaper, supportsAlternateIcons: false
        )
        #expect(outcome == .unsupported(AppIconSwitchCoordinator.unsupportedMessage))
        #expect(AppIconSwitchCoordinator.unsupportedMessage.contains("不支持"))
    }

    @Test func sameIconIsNoOp() {
        #expect(
            coordinator.outcome(current: .starlight, target: .starlight, supportsAlternateIcons: true)
                == .unchanged(.starlight)
        )
    }

    @Test func differentIconAppliesTarget() {
        #expect(
            coordinator.outcome(current: .botanical, target: .terracotta, supportsAlternateIcons: true)
                == .apply(.terracotta)
        )
        #expect(
            coordinator.outcome(current: .warmPaper, target: .botanical, supportsAlternateIcons: true)
                == .apply(.botanical)
        )
    }

    @Test func changedMessageCarriesIconTitleAndSystemNotice() {
        let message = AppIconSwitchCoordinator.changedMessage(for: .kazusaCompanion)
        #expect(message.contains("冬马和纱"))
        #expect(message.contains("你已更改图标"))
    }

    @Test func failureMessageKeepsLocalizedDescription() {
        let message = AppIconSwitchCoordinator.failureMessage(forDescription: "The operation failed.")
        #expect(message.hasPrefix("图标切换失败："))
        #expect(message.contains("The operation failed."))
    }

    @Test func blankFailureDescriptionUsesFallbackCopy() {
        #expect(
            AppIconSwitchCoordinator.failureMessage(forDescription: "   ")
                == AppIconSwitchCoordinator.emptyFailureMessage
        )
        #expect(
            AppIconSwitchCoordinator.failureMessage(forDescription: "")
                == AppIconSwitchCoordinator.emptyFailureMessage
        )
    }

    @Test func everyApplyTargetHasSystemCallArgument() {
        for target in CompanionAppIcon.allCases {
            let outcome = coordinator.outcome(
                current: .botanical, target: target, supportsAlternateIcons: true
            )
            if case .apply(let icon) = outcome {
                #expect(icon == target)
                #expect(icon.alternateIconName == target.alternateIconName)
            }
        }
    }
}
