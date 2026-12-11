# LockTodoNote 수익화 구조 전면 개선 및 광고 안정성 검증 최종 보고서

- **작성일**: 2026-11-30
- **대상 프로젝트**: LockTodoNote (`/Users/nam/projects/ios/locktodonote`)
- **기준 브랜치 / 커밋**: `main` (`35aea44` 기반 작업)
- **의존성 버전 (`Package.resolved`)**: `GoogleMobileAds 13.11.0`, `GoogleUserMessagingPlatform 3.1.0`, `Firebase 12.18.0`, `MetaAdapter (0a3d0597)`, `FBAudienceNetwork 6.22.0`

---

## 1. 기존 코드에서 발견된 문제점

1. **권한 판정 파편화 및 확장 앱 불일치**
   - 메인 앱(`PurchaseService`), 위젯/App Intents(`GlanceCardAppIntents`), `SmartLockScreenSchedule`, `PhotoQuickActionEngine`, `ReminderSyncService`가 각각 다른 방식으로 Pro 여부를 조회하고 있었음.
   - 특히 `AddToLockTodoNoteIntent`는 캐시된 `dashboardState["isPro"]`만 읽었고, `rebuiltDashboardPayload`와 `SmartLockScreenSchedule.resolve`는 `purchaseState`만 읽어 Starter Trial / 24시간 이용권 상태가 확장 앱과 어긋날 수 있었음.
2. **기능 이용 권한과 광고 제거 권한 미분리**
   - `isPro` 단일 플래그로 기능 해금과 광고 제거를 동시에 판단하고 있어, 보상형 광고 24시간 이용권(Pro 기능 해금 + 오프닝 광고 유지)과 유료 Pro(Pro 기능 해금 + 모든 광고 완전 제거)를 분리할 수 없는 구조였음.
3. **기존 7일 무료 체험(Starter Trial)의 신규 자동 지급 및 미연결 트리거**
   - 신규 설치 시 자동으로 7일 Starter Trial을 부여해 초기 유료 전환/보상형 광고 전환 구조를 왜곡하고 있었음.
   - `MonetizationTriggers.claimFirstLockScreenSuccess()`, `AppEnvironment.showProSuggestion`, `AppEnvironment.showShortcutLimitPrompt`, `MonetizationTriggers.claimTrialExpired()`, `PurchaseService.startTemporaryTrial()`, `AppEnvironment.isProInfoPresented` 등 다수의 수익화 트리거가 실제 UI와 연결되지 않은 데드 코드 상태였음.
4. **앱 오프닝 광고의 UX 침해 및 정책 미비**
   - 기존 `AppOpenAdCover`가 최대 8초간 로딩 스피너 커버로 화면을 차단하고 있었음.
   - 설치 당일(Day 0) 차단, 첫 잠금화면 활성화 전 차단, 백그라운드 4분 이상 체류 조건, 전체 화면 광고 후 15분 쿨다운, 하루 최대 3회 상한, 사진 선택기·포토 퀵 액션·설정·StoreKit·딥링크·빠른 기록 보호 규칙이 통합 정책으로 강제되지 않았음.
5. **포토 퀵 액션 무료 체험 부재 및 중첩 모달 페이월 누락**
   - `LockScreenTemplate.photoQuickActions` 전체가 유료 잠금되어 무료 사용자가 핵심 가치(잠금화면 원탭 기록)를 체험할 수 없었음.
   - `PhotoQuickActionsSettingsView`, `PhotoQuickButtonEditor` 등 시트 내부에서 `RootView`에 바인딩된 `environment.paywallRequest`를 호출하면 SwiftUI 중첩 시트 충돌로 페이월이 표시되지 않는 문제가 있었음.
   - `TemplatePickerView` 및 `LockScreenTabView`에서 `infoTemplate = nil` 직후 동기적으로 `environment.requestPaywall`을 호출하는 시트 전환 경쟁 상태가 존재했음.
6. **페이월 평생 이용권 은닉 및 투명성 부족**
   - 평생 이용권(Lifetime)이 `DisclosureGroup` 안에 접혀 있어 비교 선택성이 떨어졌음.
   - 보상형 광고 24시간 이용권 옵션과 유료 Pro(광고 완전 제거)의 차이가 구조적으로 안내되지 않았음.
7. **Firebase Analytics 이벤트 누락 및 정합성 부족**
   - 보상형 광고 전 구간(버튼 클릭 → 요청 → 로드/실패 → 표시 시도/실패 → 노출 → 수익 → 보상 → 종료 → 타임아웃/취소 → 이용권 지급/갱신/만료/복원)과 오프닝 광고 스킵 사유, `first_lock_screen_activated`, `photo_quick_action_used`, `trial_started`, `trial_converted` 등이 누락되어 있었음.

---

## 2. 광고 미노출(요청·일치율 정상 / 실제 노출 0건) 위험 원인 분석

기존 구조 및 SwiftUI/iOS 환경에서 실제 노출이 0건으로 떨어질 수 있는 원인을 전수 점검하여 아래 7가지 위험을 제거했습니다.

1. **SwiftUI 모달 전환 경쟁(Alert/Sheet Dismissal Collision)**
   - 로딩 UI를 UIKit `.alert`나 `.sheet`로 띄운 뒤 광고 로드 완료 시 즉시 `rewardedAd.present(from:)`를 호출하면, 닫히는 중인 모달 트랜지션과 충돌해 UIKit이 광고 프레젠테이션을 무음 거부함.
   - **해결**: `RewardedAdOverlayView`를 비모달 SwiftUI `.overlay`로 구현하고, `TopViewControllerResolver`가 `isBeingDismissed` / `isBeingPresented` / `transitionCoordinator != nil` 상태를 감지해 전환 완료를 짧게 대기 후 최상단 유효 `UIViewController`를 확보함.
2. **멀티 Scene / 최상단 ViewController 오탐**
   - 단순 `rootViewController`에 광고를 띄우면 Paywall Sheet, Settings NavigationStack, FullScreenCover 등이 떠 있을 때 `present`가 실패함.
   - **해결**: `TopViewControllerResolver.topViewController()`가 활성 `foregroundActive` `UIWindowScene` → `keyWindow` → presented 체인 끝까지 탐색해 실제 프레젠테이션 가능한 최상단 VC를 확보하고, `@MainActor`에서 `canPresent(from:)` 사전 검증 후 `present(from:)`를 호출함.
3. **로딩 성공 후 사용자 요청 연결 누락**
   - 사전 로딩 중인 광고가 있을 때 버튼 클릭 시 중복 요청하거나, 온디맨드 로드 완료 후 `present` 호출이 누락되는 문제.
   - **해결**: `AdService`가 `activeWatchRequest`(사용자 시청 요청), `rewardedState`(광고 객체 상태), `activeRewardedSession`(노출/보상/지급 상태)을 분리 추적하며, 진행 중인 프리로드에 자연스럽게 합류(attach)하고 로드 완료 즉시 유효한 `activeWatchRequest`가 남아 있으면 바로 표시함.
4. **만료된 사전 로드 광고 객체 재사용 실패**
   - AdMob 광고 객체는 시간이 지나면 만료되어 `canPresent(from:)` 또는 `present(from:)`가 실패함.
   - **해결**: Rewarded Ad 55분, App Open Ad 4시간 TTL(`AdPolicy`)을 적용하고, 표시 직전 `canPresent(from:)` 실패 시 1회 자동 재로딩 폴백(`allowReloadFallback: true`)을 수행함.
5. **보상 콜백과 광고 종료 콜백 순서 역전**
   - SDK/미디에이션 어댑터에 따라 `userDidEarnReward`가 `adDidDismissFullScreenContent` 직후에 도착하거나 순서가 달라질 수 있음.
   - **해결**: `recentlyDismissedSessions`에 종료 직후 세션을 잠시 유지하고, `rewardToken` 기반 멱등성 체크(`RewardedAdPassStore`)로 어느 순서로 콜백이 오든 정확히 1회만 이용권을 지급함.
6. **UMP / ATT 오연결 및 SDK 초기화 타임아웃 미처리**
   - ATT 거부 자체를 광고 요청 불가로 잘못 막거나, UMP/SDK 초기화가 지연될 때 무한 대기하는 문제.
   - **해결**: 광고 요청 가능 여부는 오직 `ConsentInformation.shared.canRequestAds` 기준으로 판단하고 ATT와 분리함. SDK 초기화 및 동의 조회에 타임아웃을 두어 앱 전체가 절대 멈추지 않도록 보장함.
7. **App Open Ad와 Rewarded Ad 간 상호 충돌**
   - 보상형 광고 종료 시 발생하는 `didBecomeActive` 이벤트를 일반 앱 복귀로 오인해 오프닝 광고가 바로 뜨는 문제.
   - **해결**: 단일 `AdService`(`FullScreenAdCoordinator`)가 두 포맷을 상호 배타적으로 관리하며, 전체 화면 광고 종료 시 `lastFullScreenAdDismissedAt`을 영구 기록해 최소 15분간 오프닝 광고를 차단함.

---

## 3. 수정 및 추가된 파일 목록

### 신규 추가 파일 (5개)
- [RewardedAdPassStore.swift](file:///Users/nam/projects/ios/locktodonote/Packages/LockTodoNoteShared/Sources/LockTodoNoteShared/Models/RewardedAdPassStore.swift): 24시간 광고 이용권 영구 저장소(UTC, high-water/monotonic/bootID 시계 역행 방어, `rewardToken` 중복 지급 방지), `SharedEntitlementResolver`, `ProSettingsPreservationStore`
- [AdPolicyEvaluator.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Core/Ads/AdPolicyEvaluator.swift): `RewardedAdState` / `RewardedAdUIState` 상태 머신, 단위 테스트 가능한 순수 `AppOpenAdPolicyEvaluator`, `AdFrequencyStore`
- [RewardedAdOverlayView.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Features/Ads/RewardedAdOverlayView.swift): 비모달 `.overlay` 기반 광고 로딩 중(취소) / 로딩 실패·시간 초과(다시 시도 / 닫기) UI
- [RewardedAdPassTests.swift](file:///Users/nam/projects/ios/locktodonote/Packages/LockTodoNoteShared/Tests/LockTodoNoteSharedTests/RewardedAdPassTests.swift): 24시간 이용권·시계 역행·중복 토큰·무제한 갱신·유료 우선·레거시 Starter Trial·포토 1버튼·Smart Lock Screen 단위 테스트 12종
- [AdPolicyAndCoordinatorTests.swift](file:///Users/nam/projects/ios/locktodonote/Tests/LockTodoNoteTests/AdPolicyAndCoordinatorTests.swift): App Open 정책 전 조건·백오프·일일 상한·Section 13 Analytics 전체 이벤트 단위 테스트

### 수정된 파일 (34개)
- **공유 패키지 (`Packages/LockTodoNoteShared`)**
  - [CardEnums.swift](file:///Users/nam/projects/ios/locktodonote/Packages/LockTodoNoteShared/Sources/LockTodoNoteShared/Models/CardEnums.swift): `LockScreenTemplate.photoQuickActions.proFeature = nil` 전환 및 세분화된 `ProFeature` 케이스 추가
  - [ProductIdentifiers.swift](file:///Users/nam/projects/ios/locktodonote/Packages/LockTodoNoteShared/Sources/LockTodoNoteShared/Models/ProductIdentifiers.swift): 기존 상품 ID 보존, `UserAccessTier`, `hasProFeatures` / `hasAdFreeAccess` / `canWatchRewardedAd` / `hasAdPass` / `hasPaidEntitlement` 분리
  - [AppGroupStore.swift](file:///Users/nam/projects/ios/locktodonote/Packages/LockTodoNoteShared/Sources/LockTodoNoteShared/AppGroup/AppGroupStore.swift): `SharedEntitlementResolver` 기반 위젯 리로드 컨텍스트 및 큐 분석 이벤트 갱신
  - [SmartLockScreenSchedule.swift](file:///Users/nam/projects/ios/locktodonote/Packages/LockTodoNoteShared/Sources/LockTodoNoteShared/Dashboard/SmartLockScreenSchedule.swift): `SharedEntitlementResolver` 연동
  - [PhotoQuickActionEngine.swift](file:///Users/nam/projects/ios/locktodonote/Packages/LockTodoNoteShared/Sources/LockTodoNoteShared/PhotoQuickActions/PhotoQuickActionEngine.swift): 무료 1버튼 즉시 기록 프로젝션(`freeMaxButtons = 1`) 및 기존 버튼/기록/설정 비파괴 보존
  - [PhotoQuickReminderScheduler.swift](file:///Users/nam/projects/ios/locktodonote/Packages/LockTodoNoteShared/Sources/LockTodoNoteShared/PhotoQuickActions/PhotoQuickReminderScheduler.swift): 만료 시 설정 유지 + Pro 경과 알림만 중단
  - [PhotoQuickActionTests.swift](file:///Users/nam/projects/ios/locktodonote/Packages/LockTodoNoteShared/Tests/LockTodoNoteSharedTests/PhotoQuickActionTests.swift): 무료 1버튼 + 확장 Pro 게이트 테스트로 업데이트
- **위젯 / App Intents (`Extensions/WidgetExtension`)**
  - [GlanceCardAppIntents.swift](file:///Users/nam/projects/ios/locktodonote/Extensions/WidgetExtension/GlanceCardAppIntents.swift): `SharedEntitlementResolver` 통일 및 만료 시 안전 템플릿 폴백
  - [GlanceCardLockScreenWidget.swift](file:///Users/nam/projects/ios/locktodonote/Extensions/WidgetExtension/GlanceCardLockScreenWidget.swift): 이용권/구독 만료 시각 타임라인 반영
  - [PhotoQuickActionIntents.swift](file:///Users/nam/projects/ios/locktodonote/Extensions/WidgetExtension/PhotoQuickActionIntents.swift): `photo_quick_action_used` 큐 적재
- **광고 / 결제 / 분석 / 앱 코어 (`LockTodoNote/Core`, `LockTodoNote/App`)**
  - [AdPolicy.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Core/Ads/AdPolicy.swift): App Open + Rewarded 2종만 허용, Debug 공식 테스트 ID / Release `Info.plist`(`GADRewardedAdUnitID`) 분리, 4분/15분/일 3회/10초 타임아웃/유한 지수 백오프 상수 정의
  - [AdService.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Core/Ads/AdService.swift): 통합 `FullScreenAdCoordinator` 전면 재구축(혼합 보상형 로딩, 노출 검증, 보상/종료 순서 독립성, 오프닝 정책 평가, UMP/어댑터 진단, Ad Inspector)
  - [AppOpenAdCover.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Features/Ads/AppOpenAdCover.swift): 8초 대기 스피너 완전 제거, `TopViewControllerResolver` 및 UIKit 차단기 감지기 추가
  - [PurchaseService.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Core/Purchases/PurchaseService.swift): 신규 Starter Trial 자동 발급 폐지(기존 사용자 잔여 기간 보존), `grantRewardedAdPass`, 포그라운드 만료 감시, StoreKit 무료 체험 판별
  - [MonetizationTriggers.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Core/Purchases/MonetizationTriggers.swift): 데드 트리거 정리
  - [AnalyticsService.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Core/Analytics/AnalyticsService.swift): Section 13 전체 이벤트 구현(25파라미터 제한 보호, `ad_impression` 수동 호출 방지)
  - [SmartLockScreenService.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Core/Automation/SmartLockScreenService.swift), [ReminderSyncService.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Core/Reminders/ReminderSyncService.swift): `SharedEntitlementResolver` 통일
  - [AppEnvironment.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/App/AppEnvironment.swift): 보상형 이용권 지급·설정 복원·첫 잠금화면 소프트 카드·단축어 제한 안내·광고 보호 플래그 연동
  - [RootView.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/App/RootView.swift): `RewardedAdOverlayView` 및 직접 지급 확인 알림, 설정 탭 보호 연동
  - [DeviceQASupport.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Core/Testing/DeviceQASupport.swift): `free`/`pro`/`adpass`/`starter` QA 오버라이드 및 Debug 전용 Ad Inspector 버튼 추가
- **UI 화면 및 로컬라이제이션 (`LockTodoNote/Features`, `LockTodoNote/Resources`)**
  - [PaywallView.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Features/Paywall/PaywallView.swift): 실제 잠금화면/포토 미리보기, 연간·월간·평생 직접 노출, 유료 Pro 광고 완전 제거 대비, 보상형 24시간 이용권 섹션, 무료 계속하기, 투명한 자동 갱신 고지
  - [SettingsTabView.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Features/Settings/SettingsTabView.swift): 유료 Pro(광고 제거 표시, 보상형 미노출) / 활성 광고 이용권(분 단위 `TimelineView` 잔여 시간·만료 예정·업그레이드) / 무료(직접 보상형 시청 버튼) 상태 UI
  - [ProTrialBanner.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Features/Paywall/ProTrialBanner.swift): `TimelineView(.periodic(from: .now, by: 60))` 기반 활성 광고 이용권 및 레거시 체험 배너
  - [TemplatePickerView.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Features/Templates/TemplatePickerView.swift), [LockScreenTabView.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Features/Home/LockScreenTabView.swift), [DashboardPreviewCard.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Features/Home/DashboardPreviewCard.swift), [OnboardingView.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Features/Onboarding/OnboardingView.swift)
  - [PhotoQuickActionsSummaryCard.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Features/PhotoQuickActions/PhotoQuickActionsSummaryCard.swift), [PhotoQuickActionsSettingsView.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Features/PhotoQuickActions/PhotoQuickActionsSettingsView.swift), [PhotoQuickButtonEditor.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Features/PhotoQuickActions/PhotoQuickButtonEditor.swift), [PhotoQuickActionsPromoView.swift](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Features/PhotoQuickActions/PhotoQuickActionsPromoView.swift)
  - [Localizable.xcstrings](file:///Users/nam/projects/ios/locktodonote/LockTodoNote/Resources/Localizable.xcstrings): 신규 키 55종 × 10개 지원 언어(`en`, `ko`, `ja`, `es`, `hi`, `de`, `fr`, `zh-Hans`, `zh-Hant`, `ar`) 번역 추가
  - [AnalyticsServiceTests.swift](file:///Users/nam/projects/ios/locktodonote/Tests/LockTodoNoteTests/AnalyticsServiceTests.swift): `paywall_view`, `purchase_restored`, `rewarded_ad_paid`/`app_open_ad_paid` 계약 반영

---

## 4. 최종 무료 / 광고 이용권 / 유료 권한 구조

| 구분 | FREE (일반 무료) | AD PASS (광고 이용권) | PRO (유료 구매 · 구독 · StoreKit 무료 체험) |
|---|---|---|---|
| **핵심 기록 (할 일·메모·기본 반복·위젯·Live Activity)** | 무제한 무료 | 무제한 | 무제한 |
| **포토 퀵 액션** | **1개 버튼 즉시 기록 무료** | 최대 4개 + 타이머 + 하루 목표 + 경과 알림 + 헤더 | 최대 4개 + 타이머 + 하루 목표 + 경과 알림 + 헤더 |
| **Pro 템플릿 / 컬러 테마 / 다중 구성 / Smart Lock Screen / 고급 반복 / Apple 미리알림 / 무제한 단축어** | 잠금 (미리보기 가능) | **24시간 전체 해금** | **전체 해금** |
| **앱 오프닝 광고** | 리텐션 보호 정책 적용 노출 | **무료와 동일한 오프닝 광고 정책 유지** | **완전 제거** |
| **보상형 광고 버튼/안내** | 노출 (시청 가능) | 활성 중 추가 시청 불가 (잔여 시간·유료 업그레이드 안내) | **미노출** |
| **기존 7일 Starter Trial 사용자** | — | — | 신규 자동 발급 폐지 · 기존 저장된 만료 시각까지 Pro + 광고 제거 유지 |

- **절대 불변 항목 보존 확인**: 기존 상품 ID(`com.namslab.glancecard.monthly`, `com.namslab.glancecard.yealy`, `com.namslab.glancecard.yearly`, `com.namslab.glancecard.lifetime`), 가격, StoreKit 결제 로직, 사용자 카드/사진/기록/설정 데이터, 10개 지원 언어 모두 보존됨.

---

## 5. 광고 요청 → 실제 노출 → 보상 → 종료 전체 호출 흐름

### 5.1 보상형 광고 (Rewarded Ad)
1. **사전 로딩**: SDK 초기화 완료 & `ConsentInformation.shared.canRequestAds == true` & `canWatchRewardedAd == true`(무료 사용자)일 때 `AdService.preloadRewardedAdIfNeeded()`가 1회 사전 로드 (`rewarded_ad_request` → `rewarded_ad_loaded`).
2. **사용자 버튼 클릭**: Paywall / Settings / 오늘 탭 소프트 카드 / Pro 템플릿 시트에서 `ads.requestRewardedAd(entryPoint:screenToken:)` 호출 (`rewarded_button_click`).
3. **즉시 표시 또는 온디맨드 대기**:
   - 유효한 사전 로드 광고 존재 시: 로딩 UI 없이 즉시 `presentRewardedAd(...)` 진입.
   - 미준비 시: 비모달 `RewardedAdOverlayView`("광고 로딩 중" / 취소) 표시 + **10초 타임아웃** 타이머 시작. 이미 프리로드 진행 중이면 중복 요청 없이 합류, 아니면 온디맨드 로드 실행.
4. **안전한 프레젠테이션**: `@MainActor`에서 `TopViewControllerResolver.resolveForPresentation()`로 트랜지션 완료 대기 후 최상단 유효 VC 확보 → `ad.canPresent(from:)` 검증(만료 시 1회 재로드 폴백) → `rewarded_ad_show_attempt` → `ad.present(from: userDidEarnRewardHandler:)`.
5. **실제 노출 및 수익 콜백**: `adDidRecordImpression` → `rewarded_ad_impression`, `paidEventHandler` → `rewarded_ad_paid`.
6. **보상 획득 및 즉시 영구 지급**: SDK의 `userDidEarnRewardHandler` 콜백 수신 시에만 `rewarded_ad_earned` 로깅 → `AppEnvironment.handleRewardedAdPassEarned` → `RewardedAdPassStore.grant(rewardToken:)`가 즉시 App Group에 기록 + `defaults.synchronize()` → `rewarded_pass_granted` / `rewarded_pass_renewed` → `ProSettingsPreservationStore` 자동 복원(`rewarded_pass_restored`) + 위젯/Live Activity 갱신.
7. **광고 종료 및 후속 보호**: `adDidDismissFullScreenContent` → `rewarded_ad_dismissed`, 사용 객체 폐기, `lastFullScreenAdDismissedAt` 기록(**15분간 App Open Ad 자동 차단**), 확인 알림 표시.

### 5.2 앱 오프닝 광고 (App Open Ad)
- `willEnterForeground` → `didBecomeActive` 진입 시 `AppOpenAdPolicyEvaluator.evaluate(...)`가 14개 보호 조건(유료/Starter Trial 제외, 설치 Day 1+, 온보딩 완료, 첫 잠금화면 활성화 완료, 백그라운드 4분+, 직전 전체화면 광고 후 15분 쿨다운, 일 3회 상한, 딥링크/빠른기록/사진선택/포토퀵액션/설정/페이월/StoreKit/보상형/콘텐츠이미표시/UIKit모달 차단)을 모두 통과하고 **이미 로드된 유효 광고가 있을 때만** 대기 커버 없이 즉시 표시. 조건 미충족 시 `app_open_ad_skipped(reason:)` 기록 후 즉시 앱 화면 제공.

---

## 6. 광고 실패 및 복구 처리 구조

- **로딩 실패 / 10초 시간 초과**: `RewardedAdOverlayView`가 "광고를 준비하지 못했어요 / 잠시 후 다시 시도해 주세요" + **다시 시도 / 닫기** UI 표시. `rewarded_ad_load_failed` 또는 `rewarded_ad_timeout` 기록. 버튼은 영구 비활성화되지 않으며 즉시 재시도 가능.
- **사용자 취소 / 화면 이탈**: 오버레이 취소 버튼 또는 `.onDisappear { ads.screenDidDisappear(screenToken:) }` 호출 시 `activeWatchRequest`를 즉시 폐기하고 `rewarded_ad_cancelled` 기록. 뒤늦게 로드가 완료되어도 절대 광고가 표시되지 않음.
- **표시 실패(`canPresent` / `didFailToPresentFullScreenContentWithError`)**: 실패 사유·오류 코드를 `rewarded_ad_show_failed` / `app_open_ad_show_failed`로 기록, 사용 객체 폐기, 상태 머신을 `.failed` → 복구 가능 상태로 초기화.
- **무한 재요청 방지**: `AdPolicy.retryDelay(forFailureCount:)`가 `[5, 15, 45, 120]`초 유한 지수 백오프 후 자동 재시도를 중단(무한 루프 차단).
- **보상 미획득 중도 종료**: `userDidEarnRewardHandler`가 호출되지 않은 상태에서 닫히면 이용권을 지급하지 않고 `rewarded_ad_dismissed(earned_reward: 0)`만 기록.

---

## 7. 광고 이용권 지급 · 만료 · 갱신 · 복원 구조

- **영구 저장 (`RewardedAdPassStore`)**: App Group(`group.com.namslab.glancecard`)에 UTC 기준 `grantedAt`, `expiresAt`(+24h), `highWaterWallClock`, `grantMonotonicSeconds`(`mach_continuous_time`), `grantBootID`(`kern.bootsessionuuid`), `grantCount`, `lastRewardToken`, `expirationReported` 저장 및 즉시 `synchronize()`.
- **중복 지급 및 조작 방어**:
  - 동일 `rewardToken` 재콜백 차단(`.duplicateRewardToken`), 활성 상태 중 중복 적립 차단(`.alreadyActive`).
  - 타임존 변경에 무관(UTC epoch 기준), 시스템 시계 역행 시 `highWaterWallClock`과 동일 부팅 세션 내 `mach_continuous_time` 경과 시간으로 만료 우회를 방어(서버 없는 클라이언트 환경에서의 최선 방어; 완전 위변조 불가 가정 금지).
- **만료 시 비파괴 폴백**: Pro 템플릿/컬러 테마는 `ProSettingsPreservationStore`에 백업 후 기본값으로만 표시 전환, 포토 퀵 액션 2~4번 버튼·타이머·목표·알림·헤더와 모든 할 일·메모·기록·사진·Smart Lock Screen 규칙·미리알림 설정은 **삭제 없이 100% 보존**.
- **갱신 시 자동 복원**: 만료 후 보상형 광고 재시청 시 무제한 재발급(`isRenewal = true`)되며 `enforceOrRestoreProPreferences`가 저장된 Pro 템플릿·테마·포토 퀵 액션 설정·경과 알림·위젯·Live Activity를 자동 복원.
- **유료 우선 적용**: 유료 Pro 구매/복원 시 `Entitlement.hasAdPass`가 `false`, `hasPaidEntitlement`·`hasAdFreeAccess`가 `true`가 되어 광고 이용권보다 유료 권한이 즉시 우선 적용됨.

---

## 8. Firebase 이벤트 목록 및 검증 결과

- **보상형 광고**: `rewarded_button_click`, `rewarded_ad_request`, `rewarded_ad_loaded`, `rewarded_ad_load_failed`, `rewarded_ad_show_attempt`, `rewarded_ad_show_failed`, `rewarded_ad_impression`, `rewarded_ad_paid`(커스텀 ILAR, 예약 이벤트 `ad_impression` 수동 호출 금지), `rewarded_ad_earned`, `rewarded_ad_dismissed`, `rewarded_ad_timeout`, `rewarded_ad_cancelled`
- **광고 이용권**: `rewarded_pass_granted`, `rewarded_pass_renewed`, `rewarded_pass_expired`, `rewarded_pass_restored`
- **앱 오프닝 광고**: `app_open_ad_request`, `app_open_ad_loaded`, `app_open_ad_load_failed`, `app_open_ad_show_attempt`, `app_open_ad_show_failed`, `app_open_ad_impression`, `app_open_ad_paid`, `app_open_ad_dismissed`, `app_open_ad_skipped`, `ad_consent_failed`
- **결제 / 전환**: `paywall_view`(기존 `paywall_seen`에서 통일), `purchase_started`, `purchase_completed`, `purchase_cancelled`, `purchase_failed`, `purchase_restored`(기존 `restore_completed`에서 통일), `trial_started`, `trial_converted`
- **제품 퍼널**: `first_lock_screen_activated`, `photo_quick_action_used`, `app_returned`, `activation_complete`
- **검증 상태**:
  - `AnalyticsService.log`에서 Firebase 25파라미터 제한 보호, `Bool` → `0/1` 변환, `ad_is_test` 테스트/운영 분리, `ad_impression` 미사용을 코드 및 단위 테스트(`AdPolicyAndCoordinatorTests.swift`, `AnalyticsServiceTests.swift`)로 작성함.
  - Firebase DebugView 실기기 수신 및 `LockTodoNoteTests` 실행은 **사용자 Step 7 수행 예정(미실행)**.
  - 참고: 기존 대시보드에 `paywall_seen` / `restore_completed` 기반 탐색 보고서가 있다면 `paywall_view` / `purchase_restored`와 함께 조회하도록 필터를 업데이트해야 함.

---

## 9. 실기기 테스트 결과 및 로그

- **본 세션에서 실행 완료된 검증**:
  1. `xcodegen generate`: 성공 (`LockTodoNote.xcodeproj` 정상 생성).
  2. `LockTodoNoteShared` 단위 테스트 (`swift test --package-path Packages/LockTodoNoteShared`): **173 / 174 통과**
     - 신규 `RewardedAdPassTests` **12/12 전체 통과** (24h 지급·재실행 유지·만료·무제한 갱신·중복 토큰 차단·활성 적립 차단·시계 역행 방어·재부팅 후 high-water 방어·만료 1회 보고·Ad Pass vs 유료 Pro 우선권·레거시 Starter Trial·포토 1버튼 프로젝션 및 복원·Smart Lock Screen 연동).
     - 업데이트된 `PhotoQuickActionTests` **전체 통과**.
     - 1건 실패는 기존 코드에 이미 존재하던 무관한 테스트(`CardMutationsTests.quickCaptureServiceParsesBulletsAndCleansMemo`, 개행 앞 공백 비교).
  3. 10개 언어 로컬라이제이션 자동 검증: 신규 키 55종 × 10개 언어 = 550개 번역 항목 및 포맷 지정자(`%@`, `%1$@`, `%d`) 일치율 **100% 통과**, 누락 키 **0건**.
- **미실행 항목 (사용자 요청에 따라 Step 7을 사용자 직접 수행으로 이관)**:
  - `LockTodoNoteTests` (앱 단위 테스트 + StoreKit 로컬 테스트) 실행
  - `LockTodoNoteUITests` / `DeviceFeatureUITests` 실행
  - 연결된 실기기(`iPad (4)` / 테스트 iPhone)에서 Google 공식 테스트 광고로 보상형·오프닝 광고 실제 노출·보상 지급·Ad Inspector 확인
  - Firebase DebugView 실시간 이벤트 수신 확인

---

## 10. 기존 사용자 데이터 및 권한 보존 검증

- **데이터 보존**: 카드/할 일/메모(`CardStore`), 사진(`LockScreenImageStore`, `PhotoQuickActionImageStore`), 포토 퀵 액션 버튼/기록/타이머(`PhotoQuickActionStore`), 저장 구성(`LayoutProfileStore`), Smart Lock Screen 규칙(`SmartLockScreenStore`), Apple 미리알림 설정(`ReminderSyncService`), 마이그레이션 키(`FlutterPreferenceKeys`)를 삭제·초기화하는 코드 없음.
- **권한 보존**:
  - 기존 유료 월간·연간(`yealy`/`yearly`)·평생 구매자 및 구독자는 StoreKit `Transaction.currentEntitlements` 및 `purchaseState` 캐시 그대로 유지되며 `hasPaidEntitlement == true`, `hasAdFreeAccess == true`.
  - 기존 7일 Starter Trial 사용자는 `locktodonote.starter_pro_trial.expires_at.v2` 만료 시각까지 Pro 기능 및 광고 제거 상태 유지(`RewardedAdPassTests.legacyStarterTrialRemainsAdFreeUntilItsStoredExpiry` 통과).

---

## 11. Debug / Release 빌드 결과

- **미실행 (Step 7 사용자 직접 수행 예정)**.
- 사용자가 바로 실행할 수 있는 검증 명령어:
  ```bash
  # 1) 앱 단위 테스트 (AdPolicyAndCoordinatorTests, AnalyticsServiceTests, StoreKit 테스트 포함)
  xcodebuild test -project LockTodoNote.xcodeproj -scheme LockTodoNote \
    -destination 'id=8199CAEF-F6D7-4F57-8D08-6DA85FF4274A' \
    -only-testing:LockTodoNoteTests

  # 2) Debug 빌드
  xcodebuild build -project LockTodoNote.xcodeproj -scheme LockTodoNote \
    -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO

  # 3) Release 빌드 (QA/테스트 광고 코드 미포함 검증)
  xcodebuild build -project LockTodoNote.xcodeproj -scheme LockTodoNote \
    -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
  ```

---

## 12. AdMob 및 App Store Connect 수동 설정 필요 사항

1. **AdMob 콘솔 — 보상형 광고 단위(Rewarded Ad Unit) 생성 및 등록 (필수)**
   - 현재 저장소에는 운영용 Rewarded Ad 단위 ID가 없어 임의 ID를 생성하지 않았습니다.
   - AdMob 콘솔에서 **Rewarded (보상형)** 광고 단위를 새로 생성한 뒤(Rewarded Interstitial 아님), `Info.plist`(또는 `project.yml`의 `GADRewardedAdUnitID` 키)에 실제 운영 단위 ID(`ca-app-pub-6169297934919363/...`)를 등록해야 합니다.
   - 미등록 상태로 Release 빌드 시 `AdPolicy.rewardedUnitID`가 `nil`을 반환해 안전하게 실패 안내(`missing_production_ad_unit_id`)를 표시하도록 방어되어 있습니다.
2. **AdMob 미디에이션 — Meta Audience Network 매핑 확인**
   - 프로젝트에 `MetaAdapter` + `FBAudienceNetwork 6.22.0`이 포함되어 있습니다. Meta는 App Open은 미지원이나 **Rewarded Ad는 지원**하므로, AdMob 콘솔의 신규 Rewarded 광고 단위 미디에이션 그룹에 Meta 배치 ID를 연결하거나 미사용 시 미디에이션 설정을 정리해 주세요.
3. **AdMob UMP(개인정보 보호 및 메시지) 확인**
   - GDPR/EEA 및 미국 주 개인정보 메시지 설정과 앱 내 "광고 개인정보 선택" 재노출 동작을 실기기에서 최종 확인해 주세요.
4. **App Store Connect 확인**
   - 기존 상품 ID(`com.namslab.glancecard.monthly`, `com.namslab.glancecard.yealy`, `com.namslab.glancecard.yearly`, `com.namslab.glancecard.lifetime`) 가격 및 프로모션/무료 체험(Introductory Offer) 설정이 의도대로 유지되는지 확인해 주세요.
   - 앱 심사 제출 시 보상형 광고 이용권(24시간 Pro 기능 해금, 자동 결제 없음) 및 앱 개인정보 처리방침(광고 식별자/데이터 수집 항목) 일치 여부를 확인해 주세요.

---

## 13. 남은 이슈 및 미검증 항목

1. **Step 7 전체 미실행 (사용자 직접 검증 예정)**:
   - `LockTodoNote` 메인 앱 / 확장 앱 Debug & Release 빌드 컴파일 확인 (Swift 6 strict concurrency 경고·오류 최종 점검 포함; 특히 `AdService.deinit`의 Task 취소 구문 등 컴파일 시 확인 권장)
   - `LockTodoNoteTests` (단위 테스트 및 StoreKit 로컬 결제/복원/환불 테스트)
   - `LockTodoNoteUITests` / `DeviceFeatureUITests`
   - 실기기 테스트 광고 노출 검증(보상형 광고 전체 경로 + 앱 오프닝 광고 + Ad Inspector + Firebase DebugView)
2. **기존 미해결 테스트 1건 (`CardMutationsTests.quickCaptureServiceParsesBulletsAndCleansMemo`)**:
   - 이번 작업 이전부터 실패하던 기존 테스트이며, 핵심 할 일/메모 파싱 로직을 건드리지 않기 위해 수정하지 않았습니다.
3. **운영 Rewarded Ad 단위 ID 미등록**:
   - 배포 전 `GADRewardedAdUnitID`를 `project.yml` / `Info.plist`에 등록하고 `xcodegen generate` 후 Release 빌드 및 실기기 검증이 필요합니다.
