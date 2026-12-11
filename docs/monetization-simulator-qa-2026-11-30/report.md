# LockTodoNote 시뮬레이터 QA — 2026-11-30

환경은 iPhone 17 Pro Max, iOS 26.1, Xcode 26.1.1입니다. 전체 자동 테스트와 광고 수동 검증은 각각 새 시뮬레이터에서 진행했습니다.

## 광고 검증

| 시나리오 | 관측 결과 |
| --- | --- |
| 무료 상태에서 설정의 보상형 광고 버튼 | Google 공식 보상형 광고가 전체 화면에서 재생됐습니다. |
| 광고 시청 완료와 닫기 | `rewarded_ad_impression`, `rewarded_ad_earned`, `rewarded_pass_granted`, `rewarded_ad_dismissed`를 확인했습니다. 24시간 이용권이 1회 발급됐고 종료 이벤트에 `earned_reward=1`이 기록됐습니다. |
| 강제 종료 후 재실행 | 오늘 화면에 `Ad Pass active`와 남은 시간이 표시됐고 Pro 템플릿 잠금 해제가 유지됐습니다. |
| 앱 오프닝 광고 | Debug QA 우회 모드에서 홈 화면으로 나갔다가 복귀했을 때 테스트 광고가 표시됐습니다. 요청·로드·표시 시도·노출·종료 이벤트를 확인했습니다. 기본 4분 정책과 15분 쿨다운은 앱 단위 테스트에서 검증했습니다. |

[광고 로그](ad-events.log) · [보상형 화면](rewarded-test-ad.png) · [지급 안내](ad-pass-granted.png) · [재실행 후](ad-pass-after-relaunch.png) · [앱 오프닝 화면](app-open-test-ad.png)

## 발견 사항

- Debug 테스트에서 보상형 광고가 노출됐고, 운영용 보상형 ID는 `Info.plist`의 `GADRewardedAdUnitID`에 `ca-app-pub-6169297934919363/1584047853`로 등록했습니다. XcodeGen 프로젝트는 이 plist를 직접 참조합니다.
- 이번 실행에서 최초 보상형 프리로드는 앱 계측 기준 17.1초 걸렸습니다. 사용자 요청 대기 한도는 10초라서, 느린 환경에서 프리로드 초기에 버튼을 누르면 시간 초과가 날 수 있습니다. 이번 시청은 캐시된 광고로 성공했습니다.
- 사전 로드된 광고에서 버튼 클릭의 `ad_request_id`와 노출·보상의 `ad_request_id`가 다르게 기록됐습니다. 이용권은 정상 지급됐으며, ID를 기준으로 Firebase에서 클릭부터 지급까지 연결하면 누락될 수 있습니다.
- 전체 테스트를 처음 막은 광고 정책 테스트의 이전 API 참조를 갱신했습니다. 앱 오프닝 UI 테스트도 현재 이벤트 이름과 포그라운드 복귀 동작에 맞췄습니다.
- 템플릿 UI 테스트 3건은 현재 화면에 없는 `home.templateSection.toggle`을 기다리다 실패했습니다. 해당 테스트의 무료 템플릿 선택·Pro 잠금 어설션은 실행되지 않았습니다.
- 일부 위젯 UI 테스트는 위젯이 미리 설치된 기기를 전제로 합니다. 새 시뮬레이터에서는 `lock=false`가 관측됐습니다. Live Activity의 시스템 화면 표시는 별도 테스트에서 통과했습니다.
- 이 실행에서는 운영 ID의 테스트 모드 응답과 로컬 이용권 지급을 확인했습니다. 지역별·사용자별 광고 재고, UMP 표시가 필요한 지역의 흐름, 실제 배포 송출률은 확인 범위 밖입니다.

## 자동 테스트 및 빌드

- 앱 단위 테스트 42개 통과. 광고 정책, Firebase 이벤트 계약, 로컬 StoreKit 구매·복원·취소를 포함합니다.
- 공유 패키지 174개 중 173개 통과. 보상형 이용권 12개 통과. `quickCaptureServiceParsesBulletsAndCleansMemo`에서 줄 끝 공백이 남는 기존 실패 1건이 재현됐습니다.
- Debug 및 Release 시뮬레이터 빌드 성공. Release 앱 번들에서 운영 보상형 ID를 확인했습니다.
- UI 테스트 최종 집계 · 통과 18개, 실패 15개, 건너뜀 5개.

## 운영 ID 테스트 모드

Release 시뮬레이터에서 운영 보상형 ID로 Google 광고를 요청했습니다. 첫 프리로드는 `com.google.admob/5` (`sdk_timeout`, 12.4초)로 실패했습니다. 다음 프리로드는 4.6초 만에 성공했고, 로딩 중 설정에서 누른 시청 요청이 해당 프리로드에 합류했습니다. `Test mode` 광고 재생·노출·종료와 이용권 1회 지급을 확인했습니다. 실기기의 일반 사용자 광고 송출과 Meta 미디에이션은 검증 범위에 포함되지 않았습니다.

[Release 광고 화면](release-rewarded-test-ad.png) · [Release 지급 안내](release-ad-pass-granted.png) · [SDK 이벤트 로그](ad-events.log)

## UI 테스트 상세

| 테스트 | 결과 |
| --- | --- |
| `LockTodoNoteUITests.DeviceFeatureUITests.test01FreeCaptureRepeatGateAndPersistence` | 실패 |
| `LockTodoNoteUITests.DeviceFeatureUITests.test02FreeLayoutLimitAndAutomaticSwitchGate` | 통과 |
| `LockTodoNoteUITests.DeviceFeatureUITests.test03ProAdvancedRepeatFourRules` | 실패 |
| `LockTodoNoteUITests.DeviceFeatureUITests.test04ProMultipleLayoutsAndOverlapProtection` | 통과 |
| `LockTodoNoteUITests.DeviceFeatureUITests.test05ProRealClockSwitchAndFallback` | 통과 |
| `LockTodoNoteUITests.DeviceFeatureUITests.test06ProAppleRemindersRoundTrip` | 실패 |
| `LockTodoNoteUITests.DeviceFeatureUITests.test07LiveActivityRendersOnDeviceNotificationCenter` | 통과 |
| `LockTodoNoteUITests.DeviceFeatureUITests.test08FreeAppleRemindersRequiresPro` | 통과 |
| `LockTodoNoteUITests.DeviceFeatureUITests.test09AdMobTestAppOpenAndProSuppression` | 통과 |
| `LockTodoNoteUITests.DeviceFeatureUITests.test10RetentionCRUDGuideAndAppOpenAdWithoutReset` | 통과 |
| `LockTodoNoteUITests.DeviceFeatureUITests.test11InstalledLockWidgetRefreshAndOpenWithoutReset` | 실패 |
| `LockTodoNoteUITests.LiveActivityPermissionRecoveryUITests.testEnableAndStartWithExistingData` | 실패 |
| `LockTodoNoteUITests.LockTodoNoteUITests.testAddingATodo` | 통과 |
| `LockTodoNoteUITests.LockTodoNoteUITests.testCompletingATodoKeepsItVisible` | 통과 |
| `LockTodoNoteUITests.LockTodoNoteUITests.testOnboardingAppearsOnFirstLaunch` | 통과 |
| `LockTodoNoteUITests.LockTodoNoteUITests.testOnboardingCanBeSkipped` | 통과 |
| `LockTodoNoteUITests.LockTodoNoteUITests.testOnboardingCapturesTheFirstTodo` | 통과 |
| `LockTodoNoteUITests.LockTodoNoteUITests.testPrimaryButtonStaysDisabledWithoutText` | 통과 |
| `LockTodoNoteUITests.LockTodoNoteUITests.testProTemplateDoesNotApplyForFreeUsers` | 실패 |
| `LockTodoNoteUITests.LockTodoNoteUITests.testSelectingAFreeTemplateMovesTheSelection` | 실패 |
| `LockTodoNoteUITests.LockTodoNoteUITests.testTemplatePickerIsOnHomeWithDefaultSelected` | 실패 |
| `LockTodoNoteUITests.LockTodoNoteUITests.testTodoSurvivesRelaunch` | 통과 |
| `LockTodoNoteUITests.LockTodoNoteUITests.testTopDestinationsAreReachable` | 통과 |
| `LockTodoNoteUITests.Release122IPadUITests.test00CleanInterruptedReleaseFixtures` | 건너뜀 |
| `LockTodoNoteUITests.Release122IPadUITests.test01UpgradeAndSettingsWithoutReset` | 건너뜀 |
| `LockTodoNoteUITests.Release122IPadUITests.test02TodoCompleteUndoRelaunchAndOwnCleanup` | 건너뜀 |
| `LockTodoNoteUITests.Release122IPadUITests.test03RecordOnlyMemoPreservesDisplay` | 건너뜀 |
| `LockTodoNoteUITests.Release122IPadUITests.test04SystemLiveActivityCompletesOwnTask` | 건너뜀 |
| `LockTodoNoteUITests.ReviewRegressionUITests.testAppleRemindersRoundTripOnQAList` | 실패 |
| `LockTodoNoteUITests.ReviewRegressionUITests.testCalendarBrowsingPinAndFollowTodayPersist` | 실패 |
| `LockTodoNoteUITests.ReviewRegressionUITests.testEditorDeletionDismissesAndPreservesOtherTask` | 통과 |
| `LockTodoNoteUITests.ReviewRegressionUITests.testEntireSeriesConfirmation` | 통과 |
| `LockTodoNoteUITests.ReviewRegressionUITests.testFreeModeStopRemainsDeletedNextWeek` | 통과 |
| `LockTodoNoteUITests.ReviewRegressionUITests.testHomeWidgetReflectsDeletionOnDevice` | 실패 |
| `LockTodoNoteUITests.ReviewRegressionUITests.testInstalledLockWidgetReflectsDeletionWithoutLiveActivity` | 실패 |
| `LockTodoNoteUITests.ReviewRegressionUITests.testLiveActivityReflectsDeletionOnSystemSurface` | 실패 |
| `LockTodoNoteUITests.ReviewRegressionUITests.testStopFutureRepeatsAndRelaunchNextDays` | 실패 |
| `LockTodoNoteUITests.ReviewRegressionUITests.testTodayOnlyAndOrdinaryDeletion` | 실패 |

UI 실패 로그

- Failed to tap "smartRepeat.open" Button: No matches found for Elements matching predicate '"smartRepeat.open" IN identifiers' from input {(
- XCTAssertEqual failed: ("XCTWaiterResult(rawValue: 2)") is not equal to ("XCTWaiterResult(rawValue: 1)") - Expected QA imported, actual QA ready
- XCTAssertEqual failed: ("XCTWaiterResult(rawValue: 2)") is not equal to ("XCTWaiterResult(rawValue: 1)") - Expected lock=true, actual QA Widget: known=true any=false lock=false
- XCTAssertTrue failed
- XCTAssertTrue failed - Actual accessory pixels:

## 디스크 정리

크래시 리포트 25개와 재생성 가능한 Xcode 빌드 중간 파일, SwiftPM·Gradle 캐시, 임시 빌드 캐시를 삭제했습니다. 이 작업에서 만든 시뮬레이터 3대는 검증이 끝난 뒤 삭제했습니다. 정리 요청 시 여유 공간은 약 3.5GiB, 캐시 정리 직후 최대 관측치는 약 8.8GiB, 최종 확인 시점에는 약 7.7GiB였습니다. 소스 코드, 기존 시뮬레이터의 앱 데이터, Xcode 배포 아카이브, 이번 QA 결과는 보존했습니다.
