# 미디어 저장소(교회 서브 PC) 전환과 Mac 실패 처리를 검증한다.
import pathlib
import shutil
import subprocess
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]


class MediaHubTests(unittest.TestCase):
    def read(self, relative: str) -> str:
        return (ROOT / relative).read_text(encoding="utf-8-sig")

    def test_media_hub_offline_skips_media_with_warning(self):
        cloud = self.read("scripts/win/cloud.ps1")
        main = self.read("scripts/win/main.ps1")
        batch = self.read("scripts/win/sync.bat")
        self.assertIn("Test-MediaHubReady", cloud)
        self.assertIn('"pp-hub:"', cloud)
        self.assertIn("Add-SyncWarning", cloud)
        self.assertIn('$script:MediaResult = "건너뜀"', cloud)
        self.assertIn("MediaResult", main)
        self.assertNotIn("Nextcloud", cloud + main + batch)
        self.assertIn('type nul > "%LOG%"', batch)
        self.assertIn('set "PP_MEDIA_REMOTE=pp-hub"', batch)

    def test_mac_uses_media_hub_and_first_sync_merge(self):
        script = self.read("scripts/mac/sync.sh")
        self.assertIn("pp-hub", script)
        self.assertIn("--resync --resync-mode newer", script)
        self.assertIn("hub-ready", script)

    def test_mac_preserves_failure_exit_code(self):
        bash = shutil.which("bash")
        candidate = pathlib.Path("C:/Program Files/Git/bin/bash.exe")
        bash = str(candidate) if candidate.exists() else bash
        if not bash:
            self.skipTest("bash required")
        script = (ROOT / "scripts/mac/sync.sh").read_text(encoding="utf-8")
        prefix = ('mkdir() { :; }; rclone() { return 7; }; ssh-keygen() { :; }; '
                  'cp() { :; }; hostname() { echo test; };\n')
        result = subprocess.run([bash, "-c", prefix + script], capture_output=True)
        self.assertEqual(result.returncode, 7, result.stderr)


if __name__ == "__main__":
    unittest.main()
