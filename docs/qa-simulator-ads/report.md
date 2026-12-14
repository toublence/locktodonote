# iOS 시뮬레이터 광고 E2E 재검증

2026-12-14 KST · b461a46 · iPhone 17 Pro Max, iOS 26.1 · Debug

현재 앱 소스를 Debug로 컴파일하고 이전 빌드의 SDK 산출물을 재사용해 링크·서명했다. 새 앱을 클린 설치해 실행했다. 원본 소스와 .xcodeproj는 수정하지 않았다. Google 공식 데모 광고만 사용했다. 운영 광고 요청·노출·클릭과 운영 광고 옵션 및 App Open 스로틀 우회 사용은 없었다. [Google 테스트 ID](https://developers.google.com/admob/ios/test-ads) · [빌드·서명](06-retry-simulator-entitlements.log) · [설치·실행](07-install-launch.log)

## 시나리오별 결과

| # | 시나리오 | 결과 | 증거 |
| --- | --- | --- | --- |
| 1 | 클린 설치, 홈 배너, 조기 프리로드 | **PASS**. 온보딩 후 홈의 하단 테스트 배너 레이아웃 정상. 이 시점까지 App Open·Interstitial·Rewarded 로드 요청 0건. | [01-home-banner.png](01-home-banner.png) |
| 2 | 첫 저장, 전면 광고, 닫기, 공유 쿨타임 | **PASS**. 첫 저장 first_action_protected, 두 번째 저장 간격 정책 스킵, 세 번째 저장에서 테스트 광고 표시. 두 번째 전면 광고를 닫은 약 38초 뒤 적격 저장에서 cooldown_90s 확인. App Open 종료 직후의 적격 저장에서도 같은 사유 확인. | [02-interstitial-shown.png](02-interstitial-shown.png) · [첫 저장](09-ad-events.log#L7) · [쿨타임 재현](08-cooldown-retest.log#L4498) |
| 3 | 일반 백그라운드 복귀의 App Open | **PASS (재시도)**. 입력 중에는 capture_active로 정상 스킵. 첫 적격 복귀에서는 2초 대기 한도를 넘겨 스킵됐고 로드는 4.082초에 완료됐다. 다음 적격 복귀에서 캐시된 광고가 표시됐고, 닫은 뒤 저장이 동작했다. 두 적격 복귀 모두 30초 백그라운드 체류와 90초 공유 쿨타임을 충족했다. | [03-app-open-shown.png](03-app-open-shown.png) · [복귀별 이벤트](09-ad-events.log#L18) |
| 4 | 보상형 광고 및 24시간 Ad Pass | **FAIL (24시간 조건)**. 테스트 광고 노출·보상·닫기·포토 퀵 액션 잠금 해제·만료 후 재잠금은 통과했다. 지급 기간은 Debug 정책에 따라 60초였다. | [04-rewarded-shown.png](04-rewarded-shown.png) · [05-ad-pass-granted.png](05-ad-pass-granted.png) · [지급·만료 시각](07-ad-pass-duration.log) |
| 5 | SDK 초기화, 미디에이션, UMP, 런타임 오류 | **FAIL (미디에이션)**. AdMob 초기화가 not_ready였고 Unity/Meta 상태는 콜백에 없었다. UMP 광고 요청 허용 조건은 통과했다. 성공 기동 이후 광고 테스트에서 앱 크래시, ViewController 표시 실패, 사유 없이 광고 콜백이 사라지는 경우는 관측되지 않았다. | [SDK 및 이벤트 로그](09-ad-events.log) |

## 요청 vs 로드 vs 실제 노출

09:54:10 쿨타임 재시험까지 앱이 기록한 포맷별 이벤트를 집계했다. Firebase의 자동 ad_impression은 중복 집계에서 제외했다.

| 포맷 | 요청 | 로드 | 로드 실패 | 스킵 | 노출 | 닫기 | 요청 대비 노출 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 배너 | 미계측 | 3 | 0 | 해당 없음 | 3 | 해당 없음 | 산출 불가 |
| Interstitial | 2 | 2 | 0 | 9 | 2 | 2 | 100% |
| App Open | 1 | 1 | 0 | 3 | 1 | 1 | 100% |
| Rewarded | 1 | 1 | 0 | 0 | 1 | 1 | 100% |
| 전면형 합계 | 4 | 4 | 0 | 12 | 4 | 4 | 100% |

- Interstitial 스킵 9건은 save_interval_not_reached 5건, cooldown_90s 2건, first_action_protected 1건, ad_not_ready 1건이다.
- App Open 스킵 3건은 entitlement_unresolved, capture_active, ad_not_ready 각 1건이다. 요청 1건이 다음 적격 복귀에서 사용됐다. 적격 복귀 기준 노출은 1/2다.
- 동일 조건의 이전 버전 측정치가 없어 Show Rate 개선 여부는 판정할 수 없다. [이벤트 집계 근거](09-ad-events.log)

## 발견 사항과 위치

1. **AdMob 초기화 실패.** SDK 콜백에 GADMobileAds:not_ready 및 Could not retrieve application configuration data가 기록됐다. 2초 폴백 이후 테스트 광고가 표시됐다. Unity Ads 및 Meta Audience Network의 ready 여부는 상태 미반환으로 판정할 수 없다. [SDK 콜백](../../LockTodoNote/Core/Ads/AdService.swift#L1987) · [런타임 로그](09-ad-events.log#L1)
2. **UMP 광고 요청 허용 확인.** 앱의 ready=1과 실제 로드를 확인했다. isReady는 UMP canRequestAds를 요구한다. 요청의 consent_state는 2였다. [준비 상태](../../LockTodoNote/Core/Ads/AdService.swift#L2038) · [요청 로그](09-ad-events.log#L9)
3. **첫 적격 App Open 복귀에서 노출 실패.** 2초 대기 한도를 넘겨 ad_not_ready로 스킵됐다. 4,082ms에 로드된 광고는 다음 복귀에 표시됐다. [2초 정책](../../LockTodoNote/Core/Ads/AdPolicy.swift#L102) · [복귀 코드](../../LockTodoNote/Core/Ads/AdService.swift#L538) · [로그](09-ad-events.log#L18)
4. **배너 요청 계측 누락.** 요청을 보내는 호출은 존재하고 앱 Analytics에는 로드·실패·노출 콜백만 기록된다. 이번 배너 콜백 세 쌍은 동일한 앱 요청 ID를 공유했다. [배너 요청 및 콜백](../../LockTodoNote/Features/Ads/AnchoredAdaptiveBannerView.swift#L134)
5. **Debug Ad Pass 지급·만료 확인.** 보상 및 닫기 콜백, App Group의 정확한 60초 만료 구간, 앱의 남은 시간 표시와 만료 후 잠금을 확인했다. 24시간은 Release 상수다. AdPassGrantNotification 자체는 로그에 별도로 기록되지 않는다. [닫기 시 알림 설정](../../LockTodoNote/Core/Ads/AdService.swift#L2276) · [기간 정책](../../Packages/LockTodoNoteShared/Sources/LockTodoNoteShared/Models/RewardedAdPassStore.swift#L8) · [보상·만료 이벤트](09-ad-events.log#L30)

## 단위 테스트 및 빌드 제한

- **AdPolicyEvaluator를 포함한 앱 단위 테스트는 미실행.** 원본 .xcodeproj에 배너 소스와 Unity 제품이 빠져 있고 배너 호출부에서 컴파일이 실패한다. 임시 XcodeGen 프로젝트는 디스크 부족으로 xcodebuild test가 중단됐다. 현재 앱의 Debug 소스를 직접 컴파일하고 시뮬레이터용 entitlement로 링크·서명해 런타임 검증을 진행했다. 초기 수동 서명 빌드의 기동 거부는 이 과정에서 해결했다. [호출부](../../LockTodoNote/App/AppShellView.swift#L66) · [원본 실패](00-unit-tests-retry.log#L9742) · [디스크 오류](03-generated-unit-tests.log#L2886) · [기동 로그](07-install-launch.log)
- **공유 패키지 177 PASS / 1 FAIL.** cleanMemoText는 첫 줄의 후행 공백 두 칸을 보존하지만 테스트는 공백 제거를 기대한다. [구현](../../Packages/LockTodoNoteShared/Sources/LockTodoNoteShared/Models/QuickCaptureService.swift#L24) · [테스트](../../Packages/LockTodoNoteShared/Tests/LockTodoNoteSharedTests/CardMutationsTests.swift#L125) · [실패 로그](00-shared-unit-tests.log#L226)

[원본 시뮬레이터 로그 압축본](07-retry-simulator.log.gz) · [쿨타임 재시험](08-cooldown-retest.log) · [광고 이벤트 발췌](09-ad-events.log)
