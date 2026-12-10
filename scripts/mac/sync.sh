#!/bin/sh
# Media/Assets <-> 교회 서브 PC 미디어 저장소(rclone 연결 pp-hub) 양방향 동기화 (Mac)

# ── 설정값 (필요하면 여기만 수정) ──────────────────────────
REMOTE_NAME="${PP_MEDIA_REMOTE:-pp-hub}"
LOCAL_PATH="$HOME/Documents/pro-presenter/Media/Assets"
STATE_DIR="$HOME/Documents/pro-presenter/.media-sync"
# ──────────────────────────────────────────────────────────

MARKER="$STATE_DIR/hub-ready"
LOG="$STATE_DIR/sync.log"

mkdir -p "$STATE_DIR" "$LOCAL_PATH"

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
    echo "[media-sync] rclone bisync 실패 — 로그: $LOG" >&2
fi
exit "$SYNC_EXIT"
