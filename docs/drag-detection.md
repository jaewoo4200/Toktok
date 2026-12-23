# 전역 드래그 감지 실험 (SPEC Q-06, F-30)

작성: 2026-10-21. 대상: macOS 26.6.2 (Darwin 25.6), Apple Silicon.
목적: 다른 앱(Finder, 데스크탑, TextEdit 등)에서 시작한 **파일 드래그**를 톡톡이 알아채고, 드래그 중인 파일 목록과 드롭/취소 시점을 알 수 있는지 확인한다.
방법은 공개 API 만 쓴다.

## 결론 (요약)

| 질문 | 답 | 근거 |
|---|---|---|
| "지금 파일을 드래그 중" 을 알 수 있나 | **예.** 왼쪽 버튼이 눌린 동안 드래그 페이스트보드 `NSPasteboard(name: .drag)` 의 `changeCount` 가 오르고(실측: mouseDown 약 90 ms 뒤) 그 안에 `public.file-url` 이 있으면 파일 드래그다. 클릭·텍스트 드래그에서는 바뀌지 않았다 | 관찰 표 |
| 드래그 중인 파일 목록 | **예.** `readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])` 로 전체 목록(순서 유지)을 읽을 수 있다. 단, changeCount 가 오른 직후 24 ms 쯤은 비어 있을 수 있어 다시 읽어야 한다 | 관찰 표 |
| 어디서 시작해도 되나 | Finder 창(데스크탑 폴더): 실측 예. 다른 앱의 파일 URL 드래그(TextEdit/미리보기 제목 아이콘 등)는 같은 페이스트보드라 같은 방식 (미실측). 파일 **약속**(NSFilePromiseReceiver)만 쓰는 드래그(사진 앱, 메일 첨부 일부)는 URL 이 없어 v1 에서는 무시 | 설계 근거 |
| 드롭·취소 시점 | **leftMouseUp 전역 이벤트.** 드롭이든 Esc 취소든 버튼을 뗄 때 끝난다. 페이스트보드는 드롭 뒤에도 내용이 남으므로(다음 mouseDown 때 이전 파일이 그대로 읽힌다) 끝을 알리는 신호로도, "드래그 중" 의 단독 근거로도 못 쓴다 | 관찰 표 |
| 필요한 권한 | 마우스 이벤트 전역 모니터, 페이스트보드 읽기, 그리고 **flagsChanged 전역 모니터까지** 손쉬운 사용 권한 없이 된다 (probe 는 trusted=false 로 돌렸는데 ⇧ 눌림/뗌이 24건 기록됐다). Esc(keyDown) 전역 감시만 문서대로 권한이 필요하다 | probe 로그 |

## 채택한 설계 (`Toktok/Wheel/DragMonitor.swift`)

1. `NSEvent.addGlobalMonitorForEvents` + `addLocalMonitorForEvents` 로 `leftMouseDown / leftMouseDragged / leftMouseUp` 을 받는다.
2. `leftMouseDown` 에서 드래그 페이스트보드의 `changeCount` 를 기억하고 50 ms 폴링을 켠다 (버튼이 눌린 동안만).
3. `leftMouseDragged` 가 올 때마다(그리고 폴링마다) `changeCount` 를 비교한다. 바뀌었고 파일 URL 이 있으면 **드래그 시작** → `onDragBegan(files)`.
   - 비용: 이벤트당 정수 비교 하나. 페이스트보드 내용은 changeCount 가 바뀐 순간 한 번만 읽는다.
4. `leftMouseUp` 에서 **드래그 끝** → `onDragEnded(point)` (point = 뗀 자리의 화면 좌표). 폴링은 `NSEvent.pressedMouseButtons` 로 놓친 mouseUp 도 잡는다 (다른 Space 로 넘어가는 등).
5. 드래그가 시작되면 그때만 `DragModifierTapMonitor` 를 켜서 `flagsChanged` 를 Core `SingleTapDetector` 에 넣는다. 드래그가 끝나면 끈다.
   - SPEC F-01 의 탭(짧게 눌렀다 뗌, 사이에 다른 키 없음)이라 **뗌 시점**에 발동한다: 눌림 뒤 설정값 `wheel.tapHoldLimit`(설정 > 드래그 휠 > 탭 홀드 한도, 기본 0.3 초, 0.15~0.8) 안에 떼야 한다. 쥐고 있는 동안(롱프레스), 다른 수정키가 더해지거나 일반 키가 끼면 발동하지 않는다.
   - ⌘Tab 의 Tab, ⌃→ 의 → 처럼 시스템이 가로채 모니터에 오지 않는 키는 뗌 때 `CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)` 로 눌림 구간 안에 키 입력이 있었는지 보고 버린다.
   - 빠른 연속 탭은 각각 발동한다 (휠을 연 키를 곧바로 다시 톡 치면 닫히고, 다른 분류 키를 치면 그 분류로 바뀐다).
   - 2026-10-27 전에는 `TapStateMachine(requiredTaps: 1)` 로 **눌림 즉시** 발동했다. 아래 관찰 표에서 ⇧ 를 누르는 순간 휠이 뜬 것은 그 때문이고, 드래그 중 ⌘(Finder 이동 강제)·⌘Tab·⌃→(Space 전환)도 휠을 띄워 드롭을 가로챘다.
6. 휠은 `NSDraggingDestination` 으로 드롭을 받는다 (`registerForDraggedTypes([.fileURL])`). 커서가 올라간 칸은 `draggingUpdated` 의 `draggingLocation` 으로 계산한다 (Core `WheelLayout.slotIndex`).
   - 버튼을 뗀 순간 전역 `leftMouseUp` 이 먼저 오고 `performDragOperation` 이 뒤따른다. 뗀 자리가 휠 안이면 450 ms 동안 드롭 콜백을 기다렸다가 닫고, 밖이면 바로 닫는다.
   - 안/밖은 `leftMouseUp` 이벤트의 화면 좌표로 판정한다 (`DragMonitor.onDragEnded(point)`). 콜백을 처리하는 순간의 커서(`NSEvent.mouseLocation`)로 재면, 바깥 링 가장자리에 던지듯 놓았을 때 커서가 이미 판정 여유(6 pt) 밖이라 드롭이 오기 전에 휠이 닫혔다. mouseUp 을 놓쳐 폴링이 알아챈 경우만 그때의 커서를 쓴다.
   - 이미 닫힌 휠에 늦게 온 드롭은 버린다 ("더 보기" 칸이 창만 다시 띄워 닫히지 않는 메뉴가 남던 경로).
   - 칸 위에서 돌려주는 드래그 연산은 소스가 허용한 것(`draggingSourceOperationMask`) 안에서 Copy → Generic → Link 순으로 고른다. Move 는 돌려주지 않는다 (소스가 원본을 지울 수 있다, F-31).

## 실험 기록

실험 프로그램: `dragprobe` (AppKit 명령줄 앱, 손쉬운 사용 권한 없음 `trusted=false`. 저장소 밖의 일회용 실험 코드라 포함하지 않았다). 전역 마우스·flagsChanged·keyDown 모니터와 20 ms 드래그 페이스트보드 폴링을 타임스탬프와 함께 기록했다.
사용자가 2026-10-21 07:35 에 데스크탑의 `toktok-samples/photo.png` 를 Finder 에서 세 번 끌었고, 같은 시각에 휠이 든 톡톡 빌드도 떠 있어 앱 로그와 맞춰 봤다.
(처음 부탁한 4종 실험은 사용자가 Claude 창 안에서만 끌어 Finder 드래그가 기록되지 않았다. 아래는 다시 한 Finder 드래그 3회.)

### 관찰 표 (probe 로그, 시각은 probe 시작 기준 초)

| 시각 | 사건 | 의미 |
|---|---|---|
| 22839.598 | `mouseDown` front=Finder, pb.change=673 | 버튼 누름. 페이스트보드에는 **직전 드래그의 photo.png 가 그대로** 남아 있다 (드롭 뒤에도 내용이 지워지지 않는다) |
| 22839.599 | `dragged #1` | 드래그 이벤트는 전역 모니터에 바로 온다 |
| 22839.691 | **`PB CHANGED` → 676**, files=[photo.png] | 드래그 시작 (mouseDown 93 ms 뒤). 유형: public.file-url, NSFilenamesPboardType 등 7개, 파일 약속 없음 |
| 22839.802 | `flagsChanged` 0x20000 (⇧ 눌림) | **손쉬운 사용 권한 없는 프로세스에도 flagsChanged 가 온다**. 앱 로그: 07:35:53.893 `wheel show convert items=5` |
| 22840.656 | `flagsChanged` 0x0 (⇧ 뗌) | 휠은 그대로 (키를 떼도 유지) |
| 22840.723 | `mouseUp` front=Finder, drags=25 | 드래그 끝. 커서는 시작점에서 26 pt 만 이동 → 휠 가운데 구멍(반지름 36) 안 → 칸 없음 → 드롭 콜백 없음. 앱 로그: `drag ended inside=true` 0.48 s 뒤 `wheel hide` |
| 22844.417 ~ 22846.267 | 2회째: PB 679, ⇧, mouseUp | 같은 결과 (이동 32 pt, 구멍 안) |
| 22844.543 → .567 | `PB CHANGED` 679 items=0 → 24 ms 뒤 items=1, **changeCount 는 그대로 679** | 소스가 `clearContents` 한 뒤 내용을 쓰기까지 잠깐 빈 상태. 이때 읽으면 "파일 없음" 으로 보이므로 감시부는 비어 있으면 다음 확인에서 다시 읽어야 한다 |
| 22847.258 ~ 22849.439 | 3회째: PB 682, ⇧ 두 번(0x20000/0x0 반복), 105 drag 이벤트, mouseUp | 이동 45 pt 이상 → 칸 위. 앱 로그 07:36:03.431 `hud show … JPG로 변환`, `wheel run convert.image.jpg`; 데스크탑에 **photo.jpg 생성** (원본 유지) |
| 22851 ~ 22854 | `mouseDown`/`mouseUp` drags=0 | 클릭만으로는 PB 가 바뀌지 않는다 (changeCount 682 유지) |

- 6 시간 넘게 돌린 동안 거짓 양성은 없었다: 클릭(수백 회)과 Claude 창 안의 텍스트 드래그 2회에서 changeCount 가 바뀌지 않았다 (670 → 670).
- `keyDown` 은 한 번도 기록되지 않았다 (사용자가 Esc 를 누르지 않음). 문서상 키 이벤트는 손쉬운 사용 권한이 필요하므로 앱(권한 있음)에서만 쓴다.
- 데스크탑·다른 앱·여러 파일 드래그는 따로 실측하지 못했다. 데스크탑은 Finder 와 같은 코드 경로이고, 다른 앱의 파일 URL 드래그도 같은 페이스트보드를 쓰므로 같은 방식으로 잡힌다 (NSDraggingDestination 이 받는 것과 같은 페이스트보드). 파일 약속만 쓰는 드래그는 URL 이 없어 v1 범위 밖.

### 실험이 바꾼 것
1. `DragMonitor.checkPasteboard`: changeCount 가 바뀌었는데 비어 있으면 lastChangeCount 를 올리지 않고 다음 이벤트/폴링에서 다시 읽는다.
2. 휠 가운데 구멍 반지름 36 → 26 pt, 파일 요약은 구멍 대신 원판 아래 캡션으로 (사용자는 30 pt 안팎만 움직여 놓는다).

## 알려진 제약
- 파일 약속만 있는 드래그(URL 없음)는 휠이 뜨지 않는다. `NSFilePromiseReceiver` 로 받으려면 드롭 시점에 파일을 받아 임시 폴더에 쓰는 경로가 필요하다 (추후).
- 휠은 드래그 이미지 창보다 아래, 다른 창보다 위(`.popUpMenu`)에 뜬다. 전체 화면 앱 위에서도 뜬다 (`.fullScreenAuxiliary`).
- 드래그 소스가 "복사/이동" 수정키(⌥, ⌘)를 자기 식으로 해석하는 것은 막지 않는다. 기본 매핑에서 ⌥ 는 쓰지 않는다.
  휠은 뗀 뒤에 뜨므로, ⌘ 를 쥐고 Finder 로 이동시키는 동안 휠이 떠서 드롭을 가로채던 충돌은 없어졌다. 휠을 띄운 뒤 다시 키를 쥔 채 칸에 놓으면 소스 마스크가 좁혀지지만, 휠은 그 안의 연산을 고르므로 드롭이 거절되지 않는다.
