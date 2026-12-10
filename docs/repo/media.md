# 미디어 저장소

`Media/Assets`는 Git 대신 교회 서브 PC의 `D:\EHWIYA\pro-presenter-media`와 양방향 동기화.
사용 명령은 `rclone bisync`, 연결 이름은 `pp-hub`.
2026-12-10부터 NAS Nextcloud와 기존 `pp-media` 연결은 사용하지 않음.

## 연결 방식

- 교회 서브 PC: 같은 PC의 폴더를 가리키는 `alias` 연결.
- 다른 PC: Tailscale(사설 연결망) 이름 `hcc-sub-pc`로 접속하는 `sftp` 연결.
- 서브 PC에는 미디어 폴더만 쓸 수 있는 SFTP 전용 계정 사용.
- 서브 PC가 꺼져 있으면 미디어 동기화는 건너뛰고 경고만 표시.

## 새 PC 자동 등록

1. 저장소를 받고 평소처럼 자동 동기화 실행하기. 추가 설정 없음.
2. 스크립트가 접속 키 `~/.ssh/pp_hub_ed25519`와 `pp-hub` 연결을 자동 생성.
3. 공개 키를 `hub/keys/<PC 이름>.pub`로 올림. 비밀 키는 PC 밖으로 나가지 않음.
4. 서브 PC의 SYSTEM 예약 작업 `PPHub-EnrollKeys`가 1분마다 등록 반영.
5. 같은 실행에서 최대 3분 기다린 뒤 미디어 동기화 진행.

`hub/keys`에서 파일을 지우면 다음 반영 때 그 PC의 접속 차단.
Mac은 공개 키 파일만 만들어 두므로 Git으로 직접 올리기 필수.

## 첫 동기화

`.media-sync/hub-ready`가 없으면 첫 동기화로 판단. 이때만 `--resync --resync-mode newer`
사용: 양쪽 파일을 합치고 같은 이름은 새 파일 유지, 삭제 없음. 성공하면 `hub-ready` 생성.
이후에는 `--resync` 없이 `--resilient --recover`로 동기화. 실패 시 자동 재초기화 없음.

## 운영 규칙

- `Media/Assets`의 `git add` 또는 커밋 금지.
- 미디어 파일 이름 변경 시 `.pro` 파일 안의 연결도 함께 변경.
- 실패 기록은 `.media-sync`에서 확인.
- `.bat`에는 영문, 숫자, 기본 기호만 사용.
