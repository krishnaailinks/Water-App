"""Offline checks for the production bundle safeguards."""

import base64
import json
import unittest

import release


def client_key(role):
    payload = base64.urlsafe_b64encode(json.dumps({"role": role}).encode())
    return "header." + payload.rstrip(b"=").decode() + ".signature"


def manifest(package=release.PACKAGE, name="1.0.4+7", code="7"):
    def attribute(key, value):
        return bytes((18, len(key))) + key.encode() + bytes((26, len(value))) + value.encode()
    return attribute("package", package) + attribute("versionName", name) + attribute("versionCode", code)


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.cfg = dict(APP_FLAVOR="prod", SUPABASE_URL="https://mobile.company.org",
                        SUPABASE_ANON_KEY="sb_publishable_" + "a" * 24)

    def test_version_matches_application(self):
        pub, app, build = release.read_versions()
        self.assertTrue(build)
        self.assertEqual(pub, app)
        self.assertGreater(int(pub.split("+")[1]), release.LAST_PLAY_CODE)

    def test_bump(self):
        self.assertEqual(release.bump("1.0.3+6", "patch"), "1.0.4+7")
        self.assertEqual(release.bump("1.0.4+7", "build"), "1.0.4+8")

    def test_gateway(self):
        self.assertEqual(release.validate_configuration(self.cfg), self.cfg["SUPABASE_URL"])
        self.cfg.update(SUPABASE_ANON_KEY=client_key("anon"))
        self.assertEqual(release.validate_configuration(self.cfg), self.cfg["SUPABASE_URL"])

    def test_wrong_backend(self):
        for url in ["http://mobile.company.org", "https://user@mobile.company.org",
                    "https://mobile.company.org/path", "https://mobile.company.org?x",
                    "https://mobile.company.org#x", "https://127.0.0.1",
                    "https://api.marutiwatersolution.com", "https://mobile-api.example.com",
                    "https://mobile.company.org.", "https://[", "https://mobile.invalid"]:
            with self.subTest(url=url), self.assertRaises(SystemExit):
                release.validate_configuration(dict(self.cfg, SUPABASE_URL=url))

    def test_rejects_non_client_keys(self):
        for key in ["", "sb_secret_" + "a" * 24, "malformed", client_key("service_role"),
                    "a.@@@@.b", client_key("authenticated")]:
            with self.assertRaises(SystemExit):
                release.validate_configuration(dict(self.cfg, SUPABASE_ANON_KEY=key))

    def test_rejects_extra_settings_and_development_flavor(self):
        for overrides in [dict(APP_FLAVOR="dev"), dict(SERVER_TOKEN="x"), dict(SENTRY_DSN=None)]:
            with self.assertRaises(SystemExit):
                release.validate_configuration(dict(self.cfg, **overrides))

    def test_exact_android_identity(self):
        expected = "1.0.4+7"
        self.assertTrue(release.matches_manifest(manifest(), expected))
        for raw in [manifest(package=release.PACKAGE + ".dev"), manifest(name=expected + "-dev"),
                    manifest(code="70"), manifest(name="1.0.3+6"), b""]:
            self.assertFalse(release.matches_manifest(raw, expected))


if __name__ == "__main__":
    unittest.main()
