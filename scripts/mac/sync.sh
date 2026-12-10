#!/bin/sh
# Media/Assets <-> 교회 서브 PC 미디어 저장소(rclone 연결 pp-hub) 양방향 동기화 (Mac)

# ── 설정값 (필요하면 여기만 수정) ──────────────────────────
REMOTE_NAME="${PP_MEDIA_REMOTE:-pp-hub}"
REPO="$HOME/Documents/pro-presenter"
LOCAL_PATH="$REPO/Media/Assets"
STATE_DIR="$REPO/.media-sync"
KEY="$HOME/.ssh/pp_hub_ed25519"
# ──────────────────────────────────────────────────────────

MARKER="$STATE_DIR/hub-ready"
LOG="$STATE_DIR/sync.log"

mkdir -p "$STATE_DIR" "$LOCAL_PATH" "$HOME/.ssh"

# 처음 한 번: 접속 키와 pp-hub 연결을 만들고 공개 키를 hub/keys에 두기(Git으로 올리면 서브 PC가 등록).
if [ ! -f "$KEY" ]; then
    ssh-keygen -q -t ed25519 -N "" -C "pp-hub $(hostname -s)" -f "$KEY"
fi
if [ -f "$REPO/hub/known_hosts" ]; then
    cp "$REPO/hub/known_hosts" "$HOME/.ssh/pp_hub_known_hosts"
fi
if ! rclone listremotes 2>/dev/null | grep -qx "$REMOTE_NAME:"; then
    rclone config create "$REMOTE_NAME" sftp host hcc-sub-pc user ppmedia \
        key_file "~/.ssh/pp_hub_ed25519" known_hosts_file "~/.ssh/pp_hub_known_hosts" \
        shell_type none md5sum_command none sha1sum_command none --non-interactive >/dev/null
fi
if [ -d "$REPO/hub/keys" ] && [ -f "$KEY.pub" ]; then
    cp "$KEY.pub" "$REPO/hub/keys/$(hostname -s).pub"
fi

# 이 저장소와의 첫 동기화: 양쪽을 합치고 같은 이름은 새 파일 유지, 삭제 없음.
if [ -f "$MARKER" ]; then
    rclone bisync "$REMOTE_NAME:" "$LOCAL_PATH" --resilient --recover --create-empty-src-dirs -v --log-file "$LOG"
else
    rclone bisync "$REMOTE_NAME:" "$LOCAL_PATH" --resync --resync-mode newer --resilient --recover --create-empty-src-dirs -v --log-file "$LOG"
fi
SYNC_EXIT=$?

if [ "$SYNC_EXIT" -eq 0 ]; then
    echo done > "$MARKER"
else
    echo "[media-sync] rclone bisync 실패 — 로그: $LOG (처음이면 hub/keys의 공개 키를 Git으로 올렸는지 확인)" >&2
fi
exit "$SYNC_EXIT"
