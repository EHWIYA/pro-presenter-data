# 미디어 저장소

`Media/Assets`는 Git 대신 교회 서브 PC의 `D:\EHWIYA\pro-presenter-media`와 양방향 동기화.
사용 명령은 `rclone bisync`, 연결 이름은 `pp-hub`.
2026-12-10부터 NAS Nextcloud와 기존 `pp-media` 연결은 사용하지 않음.

## 연결 방식

- 교회 서브 PC: 같은 PC의 폴더를 가리키는 `alias` 연결.
- 다른 PC: Tailscale(사설 연결망)로 서브 PC에 접속하는 `sftp` 연결.
- 서브 PC에는 미디어 폴더만 쓸 수 있는 SFTP 전용 계정 사용.
- PC마다 전용 키 `~/.ssh/pp_hub_ed25519` 사용. 키·주소·계정은 저장소에 기록 금지.
- 서브 PC가 꺼져 있으면 미디어 동기화는 건너뛰고 경고만 표시.

## 새 PC 추가

1. rclone 설치하기.
2. 암호 없는 키 만들기: `ssh-keygen -t ed25519 -N "" -f ~/.ssh/pp_hub_ed25519`.
3. 공개 키(`.pub`)를 서브 PC 관리자에게 전달해 등록 요청하기.
4. 관리자에게 받은 서버 키를 `~/.ssh/pp_hub_known_hosts`에 저장하기.
5. 관리자에게 받은 주소와 계정으로 `rclone.conf`에 아래 연결 추가하기.

```ini
[pp-hub]
type = sftp
host = <서브 PC 접속 주소>
user = <SFTP 전용 계정>
key_file = ~/.ssh/pp_hub_ed25519
known_hosts_file = ~/.ssh/pp_hub_known_hosts
shell_type = none
md5sum_command = none
sha1sum_command = none
```

6. `rclone lsf pp-hub: --max-depth 1`로 연결 확인하기.

## 첫 동기화

`.media-sync/hub-ready`가 없으면 첫 동기화로 판단. 이때만 `--resync --resync-mode newer`
사용: 양쪽 파일을 합치고 같은 이름은 새 파일 유지, 삭제 없음. 성공하면 `hub-ready` 생성.
이후에는 `--resync` 없이 `--resilient --recover`로 동기화. 실패 시 자동 재초기화 없음.

## 운영 규칙

- `Media/Assets`의 `git add` 또는 커밋 금지.
- 미디어 파일 이름 변경 시 `.pro` 파일 안의 연결도 함께 변경.
- 실패 기록은 `.media-sync`에서 확인.
- `.bat`에는 영문, 숫자, 기본 기호만 사용.
