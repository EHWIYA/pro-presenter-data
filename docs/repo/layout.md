# 폴더 구조

| 운영체제 | ProPresenter 기본 폴더 |
|---|---|
| Windows | `%USERPROFILE%\Documents\pro-presenter` |
| Mac | `~/Documents/pro-presenter` |

Git으로 관리하는 폴더와 ProPresenter가 사용하는 기본 폴더가 동일.

| 경로 | 저장 위치 | 역할 |
|---|---|---|
| `Libraries/` | GitHub | `.pro` 슬라이드 파일 |
| `Playlists/` | GitHub | ProPresenter 화면의 재생목록 |
| `Presets/`, `Themes/` | Git | 디자인 설정 |
| `Fonts/` | GitHub 대용량 파일 저장소 | 설치용 글꼴 |
| `Media/Assets/` | 교회 서브 PC | 영상·음원·이미지 |
| `Configuration/` | 각 PC | 해당 PC에서만 쓰는 설정 |
| `hub/` | GitHub | 미디어 저장소 서버 키와 PC별 공개 키 |

ProPresenter의 Library, Support Files, Media 위치는 모두 이 기본 폴더
아래로 설정. `%APPDATA%\LocalWorkspaces`와 함께 사용 금지.

Mac에서는 iCloud의 바탕화면 및 Documents 폴더 동기화를 꺼서 Git과
ProPresenter의 파일 잠금 충돌 방지. 경로 기본값은
[paths.standard.json](../../paths.standard.json) 참고.
