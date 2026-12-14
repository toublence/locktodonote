# LockTodoNote iOS 광고 현황

2026-12-14 기준 앱 코드와 기존 Debug QA 기록을 정리했다. AdMob 콘솔 설정 및 운영 실적은 확인하지 않았다.

AdMob 앱 ID는 `ca-app-pub-6169297934919363~4721414955`이다.

|형식|Release 운영 단위 ID|기본 Debug 테스트 단위 ID|
|---|---|---|
|적응형 배너|ca-app-pub-6169297934919363/8606002846|ca-app-pub-3940256099942544/2435281174|
|전면|ca-app-pub-6169297934919363/2039180755|ca-app-pub-3940256099942544/4411468910|
|앱 오프닝|ca-app-pub-6169297934919363/1667809967|ca-app-pub-3940256099942544/5575463023|
|보상형|ca-app-pub-6169297934919363/1584047853|ca-app-pub-3940256099942544/1712485313|

[단위 ID 및 시간 설정](../../LockTodoNote/Core/Ads/AdPolicy.swift#L11) · [앱 ID 및 운영 보상형 ID](../../LockTodoNote/Info.plist#L40)

## 앱 내 정책

- Pro, StoreKit 무료 체험, 기존 Starter Trial은 광고 면제다. 광고로 특정 템플릿을 열어도 일반 광고는 유지된다.
- 배너는 설정을 제외한 메인 탭 하단에 표시한다. 앱에서 고정 갱신 주기를 지정하지 않는다.
- 전면은 첫 유효 액션을 보호한다. 이후 저장 2회마다 후보가 된다. 템플릿 및 레이아웃 적용은 저장 횟수 조건을 생략한다. 저장 횟수는 앱 재실행 후에도 유지된다. 별도 일일 상한은 코드에 없다.
- 앱 오프닝은 두 번째 콜드 실행부터 또는 백그라운드 30초 이상 후 복귀 시 하루 최대 6회다. 대기 한도는 각각 3초와 2초다. 입력 중이거나 콘텐츠 조작이 가능해졌으면 건너뛴다.
- 전면·오프닝·보상형을 닫으면 90초간 자동 전면과 오프닝을 막는다. 사용자가 선택하는 보상형에는 이 대기 조건이 없다.
- 보상형은 사용자가 시청을 선택하고 보상을 획득하면 해당 템플릿에 Release 24시간, Debug 60초를 지급한다. 활성 상태에서는 동일 템플릿 중복 지급을 막는다. 로딩 대기 한도는 10초다.
- 전면은 다음 저장이 대상이거나 적용 직전인 경우 미리 로드하며 쿨타임 종료 15초 전부터 허용한다. 캐시 수명은 전면·보상형 55분, 오프닝 4시간이다. 자동 재시도 간격은 5·15·45·120초다.

[빈도 판정](../../LockTodoNote/Core/Ads/AdPolicyEvaluator.swift) · [트리거](../../LockTodoNote/Core/Ads/AdService.swift#L977) · [이용 권한](../../Packages/LockTodoNoteShared/Sources/LockTodoNoteShared/Models/ProductIdentifiers.swift#L144) · [보상 기간](../../Packages/LockTodoNoteShared/Sources/LockTodoNoteShared/Models/RewardedAdPassStore.swift#L10)

## 이전 시뮬레이터 결과

[QA 보고서](report.md)와 [이벤트 로그](09-ad-events.log) 기준 전면 2/2/2, 오프닝 1/1/1, 보상형 1/1/1 순으로 요청/로드/노출이 기록됐다. 배너 요청은 미계측이며 로드와 노출은 각각 3건이다. 오프닝은 첫 적격 복귀에서 로딩이 늦어 다음 적격 복귀에서 노출됐다. AdMob 초기화는 not_ready였고 Unity·Meta 상태는 미반환이었다. 운영 Show Rate 개선 여부는 미확인이다.
