# ProPresenter 22 동기화 (pp22 가지)

ProPresenter 22는 자료를 데이터베이스 한 파일에 저장합니다. 이 가지는 그중 **공유 내용만** 꺼내
문서마다 파일 하나로 저장해 GitHub에 올리고, 다른 PC가 올린 변경을 이 PC의 데이터베이스에 합쳐 넣습니다.

1. **보내기** — ProPresenter를 닫으면 공유 내용(scope 0)만 꺼내, 실제로 바뀐 문서 파일만 갱신하고 바뀐 게 있을 때만 커밋합니다. PC별 보기 상태(scope 1)는 제외합니다.
2. **받기** — GitHub에 다른 PC의 변경이 있으면, 바뀐 문서만 이 PC의 문서와 합칩니다(Loro CRDT 병합이라 양쪽 수정이 모두 남음). 합치기 전에 데이터베이스를 `%LOCALAPPDATA%\pp22-sync\db-backup`에 백업하고(최근 5개), ProPresenter가 꺼져 있을 때만 합칩니다.
3. **올리기** — GitHub에 없는 커밋이 있으면 올립니다.

실행 시점: 로그인할 때, ProPresenter를 닫고 10초 뒤, 닫혀 있는 동안 5분마다.

## 폴더

| 위치 | 내용 |
|---|---|
| `workspace/presentations/<라이브러리>/<이름>.json` | 발표 하나당 파일 하나 (읽을 수 있는 내용) |
| `workspace/playlists/presentation/<폴더>/<재생목록>.json` | 발표 재생목록 하나당 파일 하나 (곡 목록) |
| `workspace/playlists/media/…`, `workspace/playlists/audio/…` | 미디어·오디오 재생목록 하나당 파일 하나 |
| `workspace/settings/PlaylistLibrary.json` 등 | 재생목록 폴더 구조와 순서만 (곡 목록은 위 파일에) |
| `workspace/settings/*.json` | 그룹·매크로 등 작업공간 전체 설정 |
| `workspace/theme/`, `workspace/transition/` | 테마, 전환 효과 |
| `workspace/loro/<문서번호>.loro` | 다른 PC에 합쳐 넣을 때 쓰는 원본 형식 |
| `workspace/index.json` | 문서 번호 ↔ 파일 대응표 |
| `scripts/` | 내보내기·동기화·감시·설치 스크립트 |

미디어 파일(그림·영상·음원)은 GitHub에 올리지 않고 교회 서브 PC의 미디어 보관소를 거칩니다 (`scripts/pp22-media.ps1`).

- 어느 PC든 가장 마지막에 한 변경을 따릅니다: 추가, 고치기(같은 이름으로 바꿔 넣기), 지우기 모두 보관소와 다른 PC에 똑같이 반영됩니다.
- 지우거나 덮어쓴 이전 파일은 보관소의 `.pp22/trash/<날짜-시각>-<PC>/`에 30일 동안 남아 되살릴 수 있습니다.
- 두 PC에서 같은 파일을 서로 다르게 고치면 파일 시각이 더 최근인 쪽이 이기고, 진 쪽은 휴지통에 남습니다.
- 한 번에 20개가 넘는 파일이 지워지려 하면 실수일 수 있어 지우지 않고 멈추고 기록에 남깁니다.

## 설치 (ProPresenter 22 PC)

1. 이 가지를 `문서\pro-presenter-sync`에 받습니다.
2. `scripts\pp22-setup.ps1` 실행 → 동기화 전용 Python과 감시 작업 `PP22-Sync` 등록. Python은 PC에 깔린 것을 빌리지 않고 `%LOCALAPPDATA%\pp22-sync\python`에 따로 설치합니다(uv로 받은 3.13, PATH·레지스트리에 안 보임). 그래서 PC의 Python을 지우거나 바꿔도 동기화는 멈추지 않습니다.
3. `%LOCALAPPDATA%\pp22-sync\config.json`에서 `"push"`(올리기)와 `"pull"`(받기)를 켜고 끕니다. 실패하면 다음 실행 때 다시 시도합니다.
4. 두 번째 PC부터는 작업공간을 새로 가져오지 말고, 이미 쓰는 PC의 작업공간 폴더(`%APPDATA%\RenewedVision\ProPresenter\Workspaces\<번호>`)를 그대로 복사해 시작합니다. 새로 가져오면 내부 번호가 달라져 합칠 수 없습니다.

로그: `%LOCALAPPDATA%\pp22-sync\logs\sync-날짜.log`

동기화는 실행할 때마다 전용 Python이 정상인지 먼저 봅니다. PC 공용 Python을 쓰던 예전 설치는 스스로 전용으로 옮기고, 고장 나면 다시 만듭니다(30분에 한 번까지). 마지막 결과는 `%LOCALAPPDATA%\pp22-sync\status.json`에 남고, NAS가 10분마다 읽어 30분 넘게 실패하거나 멈춰 있으면 메일로 알립니다.

감시(`pp22-watch.ps1`)는 프로그램을 닫는 즉시 올리고, 10초마다 깃허브 최신 번호만 확인해 다른 PC가 올리면 바로 받아 넣습니다 (보통 30초 안에 모든 PC에 반영). 감시 파일이 바뀌면 스스로 다시 시작합니다.

## 주의

- 두 PC에서 **같은 발표를 동시에** 고쳐도 양쪽 수정이 합쳐집니다. 같은 글자를 서로 다르게 고친 경우에는 한쪽 값만 남습니다.
- 한쪽에서 지운 발표를 다른 쪽에서 고쳤다면, 고친 쪽이 이겨서 발표가 남습니다.

## 아직 없는 것

- (없음)
