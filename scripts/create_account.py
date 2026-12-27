#!/usr/bin/env python3
"""Request a dealer signup and finish email verification in the app.

    python scripts/create_account.py --check
    python scripts/create_account.py --role retailer --email shop@example.com \
        --name "Ramesh Patel" --firm "Shree Aqua Sales" --phone 9825012345 \
        --city Rajkot
    python scripts/create_account.py --role wholesaler --email sales@example.com

Use --config to select the intended project's client configuration. The default
is config/prod.json. Use only its public client key. Never supply a service key.
Enter the password at the hidden prompt, or pipe one line from a secure source
with --password-stdin. Do not put a password in the command line or shell history.

The dealer enters the emailed signup code on the app's sign-in screen. Email
confirmation must stay enabled. A verified retailer can sign in immediately.
Wholesalers also need an owner's approval. Public signup cannot provision owners.
For an existing account, use the app to sign in, resend a code or recover access.

Requires Python 3.8+ and the standard library.
"""

from __future__ import annotations

import argparse
import getpass
import json
import sys
import urllib.error
import urllib.request
import warnings
from pathlib import Path
from urllib.parse import urlsplit

REPO = Path(__file__).resolve().parent.parent
ROLES = ("retailer", "wholesaler")


class Api:
    def __init__(self, url: str, key: str) -> None:
        self.url = url.rstrip("/")
        self.key = key

    def call(self, path, body=None, token=None):
        headers = {"apikey": self.key, "Content-Type": "application/json"}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        req = urllib.request.Request(
            f"{self.url}{path}",
            data=json.dumps(body).encode() if body is not None else None,
            headers=headers,
        )
        try:
            with urllib.request.urlopen(req, timeout=45) as r:
                raw = r.read()
                return r.status, (json.loads(raw) if raw else {})
        except urllib.error.HTTPError as error:
            # Error bodies can echo submitted data. Only report the HTTP status.
            error.close()
            return error.code, {}
        except (OSError, ValueError):
            return 0, {}


def load_config(path: Path):
    try:
        cfg = json.loads(path.read_text(encoding="utf-8"))
        url = cfg["SUPABASE_URL"].strip()
        key = cfg["SUPABASE_ANON_KEY"].strip()
        parts = urlsplit(url)
    except (OSError, AttributeError, KeyError, TypeError, ValueError):
        sys.exit("Cannot read SUPABASE_URL and SUPABASE_ANON_KEY from this config.")
    local = parts.hostname in {"localhost", "127.0.0.1", "::1"}
    if (not parts.hostname or parts.username is not None or parts.query
            or parts.fragment or (parts.scheme != "https"
                                  and not (local and parts.scheme == "http"))):
        sys.exit("Use a clean HTTPS project URL. HTTP is allowed only on localhost.")
    if not key or key.startswith("sb_secret_"):
        sys.exit("Supply a public client key for the selected project.")
    return url, key


def check_project(api: Api) -> bool:
    status, settings = api.call("/auth/v1/settings")
    if status != 200 or not isinstance(settings, dict):
        print(f"Could not check the auth settings (HTTP {status}).")
        return False
    if settings.get("disable_signup") is not False:
        print("Public signup is disabled or its status is unknown.")
        return False
    if settings.get("mailer_autoconfirm") is not False:
        print("Enable email confirmation and configure the signup code template first.")
        return False
    providers = settings.get("external")
    if isinstance(providers, dict) and providers.get("email") is False:
        print("Email signup is disabled.")
        return False
    print("Signup is open and email confirmation is required.")
    return True


def read_password(from_stdin: bool) -> str:
    if from_stdin:
        password = sys.stdin.readline().rstrip("\r\n")
    else:
        with warnings.catch_warnings():
            warnings.simplefilter("error", getpass.GetPassWarning)
            try:
                password = getpass.getpass("Dealer password: ")
                repeat = getpass.getpass("Confirm password: ")
            except (getpass.GetPassWarning, EOFError, OSError):
                sys.exit("A hidden prompt is unavailable. Use --password-stdin.")
        if password != repeat:
            sys.exit("The passwords do not match.")
    if not password.strip():
        sys.exit("A password is required.")
    return password


def main() -> int:
    p = argparse.ArgumentParser(
        description="Request a dealer signup with email code verification.",
        allow_abbrev=False,
        epilog="Enter the emailed signup code in the app. Wholesalers also "
               "require owner approval. Owner provisioning is restricted.")
    p.add_argument("--config", default="config/prod.json",
                   help="Supabase app config (default config/prod.json)")
    p.add_argument("--check", action="store_true",
                   help="check auth settings without creating an account")
    p.add_argument("--role", choices=ROLES, help="dealer role")
    p.add_argument("--email", help="dealer's sign-in address")
    p.add_argument("--password-stdin", action="store_true",
                   help="read one password line from a secure pipe")
    p.add_argument("--name", help="full name (defaults to the email prefix)")
    p.add_argument("--firm", help="firm name (defaults to the full name)")
    p.add_argument("--phone", default="", help="10-digit mobile number")
    p.add_argument("--city", default="Botad")
    p.add_argument("--state", default="Gujarat")
    p.add_argument("--gst", help="GST number")
    p.add_argument("--address", help="business address")
    # Reject the old option before argparse can echo its value in an error.
    if any(arg == "--password" or arg.startswith("--password=")
           for arg in sys.argv[1:]):
        p.error("Use the hidden password prompt or --password-stdin.")
    args = p.parse_args()
    if not args.check and (not args.role or not (args.email or "").strip()):
        p.error("--role and --email are required unless using --check")

    url, key = load_config(REPO / args.config)
    api = Api(url, key)
    print(f"Project host: {urlsplit(url).hostname}")
    if not check_project(api):
        return 1
    if args.check:
        return 0

    email = args.email.strip()
    name = args.name or email.split("@")[0]
    metadata = {
        "role": args.role,
        "full_name": name,
        "firm_name": args.firm or name,
        "phone": args.phone,
        "city": args.city,
        "state": args.state,
    }
    if args.gst:
        metadata["gst_number"] = args.gst
    if args.address:
        metadata["address"] = args.address

    status, body = api.call("/auth/v1/signup", {
        "email": email,
        "password": read_password(args.password_stdin),
        "data": metadata,
    })
    if status not in (200, 201) or not isinstance(body, dict):
        print(f"Signup request failed (HTTP {status}). Check the project and email settings.")
        return 1
    # A configuration change after the settings check must not leave an
    # authenticated session in this registration helper.
    token = body.get("access_token")
    if token:
        api.call("/auth/v1/logout?scope=local", {}, token=token)
        print("Unexpected automatic sign-in. Check email confirmation before retrying.")
        return 1
    user = body.get("user") or body
    if not isinstance(user, dict) or not user.get("id"):
        print("The server did not acknowledge signup. Check the account before retrying.")
        return 1

    print("Signup requested. Enter the emailed signup code in the app to verify the address.")
    if args.role == "wholesaler":
        print("After verification, an owner must approve this wholesaler in the dealer queue.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
