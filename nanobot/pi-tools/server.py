#!/usr/bin/env python3
"""MCP "pi-tools": restricted home-server tools for nanobot.

Runs as a child process of nanobot (stdio) outside the shell sandbox, so the LLM never sees the
credentials. Almost everything is read-only; the only action that changes something is pausing
Pi-hole blocking (10 minutes at most) and resuming it.
The agent answers in the language of its workspace files, whatever the language here.
"""
import json
import os
import shutil
import subprocess
import time
import urllib.error
import urllib.request

from mcp.server.fastmcp import FastMCP

PIHOLE = os.environ.get("PIHOLE_URL", "http://127.0.0.1:8089").rstrip("/") + "/api"
PASSWORD = os.environ.get("PIHOLE_PASSWORD", "")
# The process runs without the systemd bus or sudo (NoNewPrivileges), so service state is
# inferred from /proc: service name -> text that must appear.
SERVICES = {
    "pihole-FTL": "pihole-FTL",
    "unbound": "unbound",
    "tailscaled": "tailscaled",
    "syncthing": "syncthing",
    "dashboard": "/root/dashboard.py",
    "nanobot": "nanobot serve",
    "minidlna": "minidlnad",
}
MAX_PAUSE_MIN = 10

mcp = FastMCP("pi-tools")
_session = {"sid": "", "at": 0.0}


def _auth() -> None:
    body = json.dumps({"password": PASSWORD}).encode()
    req = urllib.request.Request(f"{PIHOLE}/auth", data=body, method="POST",
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=4) as r:
        _session["sid"] = json.loads(r.read())["session"].get("sid") or ""
        _session["at"] = time.time()


def _api(method: str, path: str, payload: dict | None = None) -> dict:
    """Pi-hole API call; renews the session if it expired."""
    for attempt in (1, 2):
        if not _session["sid"] or time.time() - _session["at"] > 240:
            _auth()
        headers = {"Content-Type": "application/json"}
        if _session["sid"]:
            headers["X-FTL-SID"] = _session["sid"]
        data = json.dumps(payload).encode() if payload is not None else None
        req = urllib.request.Request(f"{PIHOLE}{path}", data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=6) as r:
                body = r.read()
                _session["at"] = time.time()
                return json.loads(body) if body else {}
        except urllib.error.HTTPError as e:
            if e.code == 401 and attempt == 1:
                _session["sid"] = ""
                continue
            raise
    return {}


def _run(*cmd: str, timeout: int = 4) -> str:
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout).stdout.strip()
    except Exception as e:  # noqa: BLE001
        return f"error: {e}"


def _running_services() -> dict:
    cmdlines = []
    for pid in os.listdir("/proc"):
        if pid.isdigit():
            try:
                with open(f"/proc/{pid}/cmdline", "rb") as f:
                    cmdlines.append(f.read().replace(b"\0", b" ").decode(errors="ignore"))
            except OSError:
                continue
    return {name: ("active" if any(pat in c for c in cmdlines) else "not found")
            for name, pat in SERVICES.items()}


def _clamp(n: int, lo: int, hi: int) -> int:
    return max(lo, min(hi, int(n)))


@mcp.tool()
def pi_status() -> dict:
    """Raspberry Pi status: temperature, RAM, disk, load, uptime and services."""
    temp = None
    try:
        temp = int(open("/sys/class/thermal/thermal_zone0/temp").read()) / 1000
    except Exception:  # noqa: BLE001
        pass
    mem = {}
    for line in open("/proc/meminfo"):
        k, _, v = line.partition(":")
        if k in ("MemTotal", "MemAvailable"):
            mem[k] = int(v.split()[0]) // 1024
    disks = {}
    for name, path in (("sd", "/"), ("ssd", "/mnt/ssd")):
        try:
            if name == "ssd" and not os.path.ismount(path):
                raise OSError("not mounted")
            u = shutil.disk_usage(path)
            disks[name] = {"used_gb": round(u.used / 1e9, 1), "total_gb": round(u.total / 1e9, 1),
                           "pct": round(100 * u.used / u.total)}
        except Exception:  # noqa: BLE001
            disks[name] = "unavailable"
    up = float(open("/proc/uptime").read().split()[0])
    return {
        "temperature_c": temp,
        "ram_mb": {"total": mem.get("MemTotal"), "available": mem.get("MemAvailable")},
        "disk": disks,
        "load_1_5_15": [round(x, 2) for x in os.getloadavg()],
        "uptime_hours": round(up / 3600, 1),
        "services": _running_services(),
    }


@mcp.tool()
def net_check() -> dict:
    """Network diagnostics: gateway, internet and local DNS (Pi-hole)."""
    gw = ""
    for line in _run("ip", "route", "show", "default").splitlines():
        parts = line.split()
        if "via" in parts:
            gw = parts[parts.index("via") + 1]
            break

    def ping(ip: str) -> str:
        out = _run("ping", "-c", "1", "-W", "2", ip, timeout=4)
        for token in out.split():
            if token.startswith("time="):
                return f"ok ({token[5:]} ms)"
        return "no reply"

    dns = _run("dig", "+short", "+time=2", "+tries=1", "google.com", "@127.0.0.1")
    return {
        "gateway": {"ip": gw, "ping": ping(gw) if gw else "no gateway"},
        "internet": {"1.1.1.1": ping("1.1.1.1"), "8.8.8.8": ping("8.8.8.8")},
        "local_dns": "ok" if dns else "not resolving",
    }


@mcp.tool()
def pihole_summary() -> dict:
    """Pi-hole summary: queries, blocked, percentage, domains on lists and blocking state."""
    s = _api("GET", "/stats/summary")
    q = s.get("queries", {})
    blocking = _api("GET", "/dns/blocking")
    return {
        "queries_total": q.get("total"),
        "blocked": q.get("blocked"),
        "percent_blocked": round(q.get("percent_blocked", 0), 1),
        "unique_domains": q.get("unique_domains"),
        "active_clients": s.get("clients", {}).get("active"),
        "domains_on_lists": s.get("gravity", {}).get("domains_being_blocked"),
        "blocking": blocking.get("blocking"),
        "pause_left_s": blocking.get("timer"),
    }


@mcp.tool()
def pihole_top_clients(count: int = 10) -> list:
    """Devices with the most DNS queries (name, ip, queries)."""
    d = _api("GET", f"/stats/top_clients?count={_clamp(count, 1, 25)}")
    return [{"name": c.get("name") or c.get("ip"), "ip": c.get("ip"), "queries": c.get("count")}
            for c in d.get("clients", [])]


@mcp.tool()
def pihole_top_blocked(count: int = 10) -> list:
    """Domains most blocked by Pi-hole."""
    d = _api("GET", f"/stats/top_domains?blocked=true&count={_clamp(count, 1, 25)}")
    return [{"domain": x.get("domain"), "blocks": x.get("count")} for x in d.get("domains", [])]


@mcp.tool()
def pihole_devices() -> list:
    """Devices with a DHCP lease on the LAN (name, ip, mac, expiry)."""
    d = _api("GET", "/dhcp/leases")
    out = []
    for lease in d.get("leases", []):
        out.append({"name": lease.get("name") or "(no name)", "ip": lease.get("ip"),
                    "mac": lease.get("hwaddr"),
                    "expires": time.strftime("%Y-%m-%d %H:%M", time.localtime(lease.get("expires", 0)))})
    return sorted(out, key=lambda x: tuple(int(p) for p in (x["ip"] or "0.0.0.0").split(".")))


@mcp.tool()
def pihole_recent_queries(client_ip: str = "", count: int = 20) -> list:
    """Latest DNS queries, optionally for one device (by IP). 50 at most."""
    path = f"/queries?length={_clamp(count, 1, 50)}"
    if client_ip:
        if not all(c.isdigit() or c == "." for c in client_ip):
            return [{"error": "invalid client_ip"}]
        path += f"&client_ip={client_ip}"
    d = _api("GET", path)
    return [{"time": time.strftime("%H:%M:%S", time.localtime(q.get("time", 0))),
             "domain": q.get("domain"), "status": q.get("status"),
             "client": (q.get("client") or {}).get("name") or (q.get("client") or {}).get("ip")}
            for q in d.get("queries", [])]


@mcp.tool()
def pihole_pause(minutes: int = 5) -> dict:
    """Pauses Pi-hole ad blocking for N minutes (1 to 10); it resumes by itself.
    Use it only when the user explicitly asks (e.g. a website will not open because of blocking)."""
    minutes = _clamp(minutes, 1, MAX_PAUSE_MIN)
    r = _api("POST", "/dns/blocking", {"blocking": False, "timer": minutes * 60})
    return {"blocking": r.get("blocking"), "resumes_in_min": minutes}


@mcp.tool()
def pihole_resume() -> dict:
    """Resumes Pi-hole blocking right now."""
    r = _api("POST", "/dns/blocking", {"blocking": True})
    return {"blocking": r.get("blocking")}


if __name__ == "__main__":
    mcp.run()
