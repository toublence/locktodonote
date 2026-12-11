# 운영 광고 단위 iPad 실기기 검증 — 2026-12-01

## 결론

보상형·앱 오프닝 광고는 운영 광고 단위로 iPad 실기기에서 로드·표시·보상·닫기·다음 광고 미리 로드까지 통과했다. 검증 중 발견한 "광고 닫은 뒤 다음 보상형 광고 미리 로드 누락"을 수정한 뒤 전체 시나리오가 통과했다.

## 환경

- iPad Air 11인치 M2, iPadOS 26.6.2, 앱 1.1.8 (18), Debug 개발 서명
- 운영 광고 단위: 앱 오프닝 `ca-app-pub-6169297934919363/1667809967`, 보상형 `ca-app-pub-6169297934919363/1584047853`
- 이 iPad를 Google 테스트 기기로 등록. Ad Inspector가 열린 뒤에만 광고 표시를 허용했다(Ad Inspector는 테스트 기기에서만 열림). 모든 광고에 `Test mode` 표시가 있어 과금·무효 트래픽 위험이 없다.
- 이용권: Debug 60초(테스트 요청대로 1분), Release 24시간 (`RewardedAdPassPolicy`)
- 실행: `-device-qa -device-qa-ads -qa-bypass-app-open-throttle -qa-entitlement free -qa-production-ads -qa-test-device auto`. 데이터 초기화 없음. 종료 시 `-device-qa-restore`로 원래 데이터를 복원하고 일반 모드로 재실행.
- 테스트: `DeviceFeatureUITests/test12ProductionUnitsRewardedAndAppOpenOnDevice` 통과 (163초)

## 결과

| 항목 | 결과 |
|---|---|
| UMP → SDK 시작, Meta 어댑터 | 통과 (`GADMobileAds:ready`, `Facebook:ready`) |
| 운영 보상형 광고 로드 | 통과, 약 1~2초 |
| 운영 앱 오프닝 광고 로드 | 통과 |
| Photo 템플릿 시트 → 보상형 광고 → 끝까지 시청 → 닫기 → Photo 적용 | 통과 |
| 닫은 직후 다음 보상형 광고 미리 로드 | 수정 후 통과 (`rewarded=ready`) |
| 1분 뒤 만료 → 기본 템플릿 복귀, Photo 다시 잠금 | 통과 |
| 두 번째 보상형 광고(D-Day) | 통과 |
| 백그라운드 복귀 시 앱 오프닝 광고 표시·닫기 | 통과 |
| 앱 단위 테스트 | 44개 통과 |
| Release 빌드 | 성공. QA 인자·로그 문자열 0건, 운영 ID 포함 |

## 발견·수정한 문제

광고가 닫히는 순간(또는 광고를 눌러 외부로 나갔다 돌아올 때) `UIApplication.applicationState`가 일시적으로 `.background`로 읽히면 다음 보상형 광고 미리 로드를 건너뛰었다. 이후 `didBecomeActive`가 오지 않아 세션 내내 다시 시도하지 않았다(2분 넘게 `rewarded=idle` 관측). 이 상태에서는 버튼을 누를 때 받아오는 경로로만 광고가 나와 대기와 실패 확률이 커진다.

수정: `AdService.preloadRewardedAdIfNeeded()`가 background로 읽혀 건너뛸 때 2초 간격으로 최대 5회 다시 시도한다(`AdPolicy.deferredPreloadDelay`, `deferredPreloadMaxAttempts`).

## 남은 확인 사항

- Unity 미디에이션 어댑터 `not_ready`. Unity 수요를 쓰는 경우 AdMob·Unity 설정 확인 필요.
- 공유 패키지 테스트 178개 중 `quickCaptureServiceParsesBulletsAndCleansMemo` 1개 실패. 메모 줄바꿈 처리 테스트로 광고와 무관하다.
- 앱 1.1.8 (18)이 이미 업로드된 빌드 번호라면 출시 전에 빌드 번호를 올려야 한다.
- 실제 사용자 노출·수익은 AdMob의 광고 재고(fill)와 지역별 동의 화면에 따라 달라지며, 이번 검증 범위 밖이다.

## 증거

- `xcodebuild-ipad.log`: 단계별 `PROD_AD_QA` 진단 라벨
- `prod-ad-inspector.png`: 테스트 기기 검증
- `prod-photo-sheet.png`, `prod-rewarded-photo-before-close.png`, `prod-photo-granted.png`
- `prod-rewarded-dday-before-close.png`
- `prod-app-open-showing.png`, `prod-app-open-closed.png`
