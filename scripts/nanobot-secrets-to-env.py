#!/usr/bin/env python3
"""Moves the plain-text secrets in nanobot's config.json into its .env and leaves ${VAR} references.

The WebUI stores provider keys as they are in config.json, so any audit or copy of the file
exposes them. With ${VAR}, config.json can be read without secrets (Gemini, Telegram and the MCP
server already work this way).

Usage:  sudo nanobot-secrets-to-env [--dry-run]
Walks providers.* and channels.* (keys apiKey/token/secret/password). It is idempotent.
Message language: PI_LANG=es|en in /etc/pi-lang.env (default es).
"""
import json
import os
import re
import shutil
import subprocess
import sys

CFG = "/home/dietpi/.nanobot/config.json"
ENVF = "/home/dietpi/.nanobot/.env"
SECRET_KEY = re.compile(r"^(api_?key|token|token_issue_secret|secret|password)$", re.I)


def _lang() -> str:
    """PI_LANG from the environment or /etc/pi-lang.env (es | en, default es)."""
    value = os.environ.get("PI_LANG", "")
    if not value:
        try:
            with open("/etc/pi-lang.env") as f:
                for line in f:
                    if line.startswith("PI_LANG="):
                        value = line.split("=", 1)[1]
        except OSError:
            pass
    return "en" if value.strip().strip("\"'").lower() == "en" else "es"


LANG = _lang()


def tx(es: str, en: str) -> str:
    return en if LANG == "en" else es


def snake_upper(name: str) -> str:
    return re.sub(r"(?<!^)(?=[A-Z])", "_", name).replace("-", "_").upper()


def env_name(section: str, owner: str, key: str) -> str:
    if section == "providers":
        return f"{snake_upper(owner)}_API_KEY"
    return f"{snake_upper(owner)}_{snake_upper(key)}"


def main():
    dry = "--dry-run" in sys.argv
    if os.geteuid() != 0 and not dry:
        sys.exit(tx("Ejecuta con sudo", "Run with sudo"))
    cfg = json.load(open(CFG))
    env_lines = open(ENVF).read().splitlines() if os.path.exists(ENVF) else []
    env_names = {line.split("=", 1)[0] for line in env_lines if "=" in line}

    moves = []
    for section in ("providers", "channels"):
        for owner, body in (cfg.get(section) or {}).items():
            if not isinstance(body, dict):
                continue
            for key, value in body.items():
                if SECRET_KEY.match(key) and isinstance(value, str) and value and not value.startswith("${"):
                    moves.append((section, owner, key, value, env_name(section, owner, key)))

    if not moves:
        print(tx("No hay secretos en texto plano en providers/channels.", "No plain-text secrets in providers/channels."))
        return
    for section, owner, key, value, name in moves:
        print(f"  {section}.{owner}.{key} ({value[:4]}...) -> ${{{name}}}")
    if dry:
        print(tx("(simulacro: no se cambió nada)", "(dry run: nothing was changed)"))
        return

    shutil.copy2(CFG, CFG + ".bak.secrets")
    shutil.copy2(ENVF, ENVF + ".bak.secrets")
    for section, owner, key, value, name in moves:
        if name in env_names:
            sys.exit(tx(f"{name} ya existe en .env con otro valor; revisa a mano antes de continuar.",
                        f"{name} already exists in .env with another value; check it by hand first."))
        env_lines.append(f"{name}={value}")
        env_names.add(name)
        cfg[section][owner][key] = "${" + name + "}"

    with open(ENVF, "w") as f:
        f.write("\n".join(env_lines) + "\n")
    shutil.chown(ENVF, "dietpi", "dietpi")
    os.chmod(ENVF, 0o600)
    json.dump(cfg, open(CFG, "w"), indent=2, ensure_ascii=False)
    shutil.chown(CFG, "dietpi", "dietpi")
    os.chmod(CFG, 0o600)
    print(tx(f"{len(moves)} secretos movidos a {ENVF}. Respaldos: *.bak.secrets",
             f"{len(moves)} secrets moved to {ENVF}. Backups: *.bak.secrets"))
    subprocess.run(["systemctl", "restart", "nanobot"])
    print(tx("nanobot reiniciado.", "nanobot restarted."))


if __name__ == "__main__":
    main()
