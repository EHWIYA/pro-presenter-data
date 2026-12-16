# ProPresenter 22 동기화 (pp22 가지)

ProPresenter 22는 자료를 데이터베이스 한 파일에 저장합니다. 이 가지는 그중 **공유 내용만** 꺼내
문서마다 파일 하나로 저장해 GitHub에 올립니다.

```
ProPresenter 22 종료
   ↓ (감시 작업 PP22-Sync)
데이터베이스 복사본에서 공유 내용(scope 0)만 꺼냄  ← PC별 보기 상태(scope 1)는 제외
   ↓
내용이 실제로 바뀐 문서 파일만 갱신 → 바뀐 게 있을 때만 커밋 → GitHub
```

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

미디어 파일은 GitHub에 올리지 않습니다 (교회 서브 PC 미디어 저장소 방식 유지 예정).

## 설치 (ProPresenter 22 PC)

1. 이 가지를 `문서\pro-presenter-sync`에 받습니다.
2. `scripts\pp22-setup.ps1` 실행 → Python 환경과 감시 작업 `PP22-Sync` 등록.
3. GitHub 올리기는 `%LOCALAPPDATA%\pp22-sync\config.json`의 `"push"` 값으로 켜고 끕니다. 켜져 있으면 GitHub에 없는 커밋이 있을 때마다 올리고, 실패하면 다음 실행 때 다시 시도합니다.

로그: `%LOCALAPPDATA%\pp22-sync\logs\sync-날짜.log`

## 아직 없는 것

- 다른 PC의 데이터베이스에 받아 온 내용을 합쳐 넣는 기능 (두 번째 22 PC에서 시험 후 추가)
- 미디어 동기화 연결
