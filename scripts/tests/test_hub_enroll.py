# 새 PC 자동 등록(접속 키 생성·공개 키 등록·서브 PC 반영) 규칙을 검증한다.
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
PATTERN = r"^ssh-ed25519 [A-Za-z0-9+/]+={0,2} pp-hub [A-Za-z0-9._-]+$"


class HubEnrollTests(unittest.TestCase):
    def read(self, relative: str) -> str:
        return (ROOT / relative).read_text(encoding="utf-8-sig")

    def test_client_creates_key_remote_and_publishes_only_public_key(self):
        hub = self.read("scripts/win/hub.ps1")
        for phrase in ("ssh-keygen.exe", "rclone config create pp-hub sftp",
                       "hub/keys/$env:COMPUTERNAME.pub", "$key.pub", "git push"):
            self.assertIn(phrase, hub)
        self.assertNotIn("Get-Content -LiteralPath $key ", hub)
        self.assertNotRegex(hub, r'git commit -m "[^"]*" --')

    def test_main_reloads_media_scripts_after_pull(self):
        main = self.read("scripts/win/main.ps1")
        self.assertIn('foreach ($part in @("cloud", "hub"))', main)
        self.assertLess(main.index("Invoke-GitRemote"), main.index('@("cloud", "hub")'))

    def test_hub_accepts_only_pp_hub_ed25519_keys(self):
        enroll = self.read("scripts/win/hub-enroll.ps1")
        self.assertIn(PATTERN, enroll)
        good = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOZi pp-hub HCC-PC"
        for bad in ("ssh-rsa AAAA pp-hub X", good + " extra", 'command="x" ' + good,
                    "ssh-ed25519 AAAA other HCC-PC"):
            self.assertIsNone(re.match(PATTERN, bad), bad)
        self.assertIsNotNone(re.match(PATTERN, good))

    def test_published_keys_and_known_hosts_are_valid(self):
        hosts = self.read("hub/known_hosts").splitlines()
        self.assertTrue(hosts and all(line.startswith("hcc-sub-pc ") for line in hosts))
        for path in (ROOT / "hub/keys").glob("*.pub"):
            self.assertRegex(path.read_text(encoding="utf-8").strip(), PATTERN)


if __name__ == "__main__":
    unittest.main()
