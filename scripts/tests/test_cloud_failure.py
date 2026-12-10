# 실제 스크립트를 가짜 rclone으로 실행해 실패 종료와 안전한 재시도를 검증한다.
import os
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]


class CloudFailureTests(unittest.TestCase):
    def run_windows_sync(self, temporary, ready):
        folder = pathlib.Path(temporary)
        target = folder / "Documents/pro-presenter/.media-sync"
        target.mkdir(parents=True)
        if ready:
            (target / "hub-ready").write_text("done")
        source = (ROOT / "scripts/win/sync.bat").read_text()
        source = source.replace("rclone bisync", 'call "%FAKE_RCLONE%" bisync')
        (folder / "sync.bat").write_text(source)
        fake = folder / "rclone.bat"
        fake.write_text('@echo off\necho %*>>"%USERPROFILE%\\calls.txt"\nexit /b 7\n')
        env = dict(os.environ, USERPROFILE=temporary, FAKE_RCLONE=str(fake),
                   PP_SYNC_MAX_ATTEMPTS="2", PP_SYNC_RETRY_DELAY="0")
        result = subprocess.run(["cmd", "/c", str(folder / "sync.bat")],
                                env=env, capture_output=True)
        calls = (folder / "calls.txt").read_text(errors="replace").splitlines()
        self.assertEqual(result.returncode, 7, result.stdout)
        self.assertEqual(len(calls), 2)
        self.assertTrue(all("pp-hub:" in call for call in calls))
        self.assertTrue(all("--resilient --recover" in call for call in calls))
        return calls, target

    @unittest.skipUnless(os.name == "nt", "Windows batch required")
    def test_windows_retry_never_enables_resync_after_first_sync(self):
        with tempfile.TemporaryDirectory() as temporary:
            calls, target = self.run_windows_sync(temporary, ready=True)
            self.assertTrue(all("--resync" not in call for call in calls))
            self.assertTrue((target / "hub-ready").exists())

    @unittest.skipUnless(os.name == "nt", "Windows batch required")
    def test_windows_first_hub_sync_merges_and_keeps_newer(self):
        with tempfile.TemporaryDirectory() as temporary:
            calls, target = self.run_windows_sync(temporary, ready=False)
            self.assertTrue(all("--resync --resync-mode newer" in call for call in calls))
            self.assertFalse((target / "hub-ready").exists())


if __name__ == "__main__":
    unittest.main()
