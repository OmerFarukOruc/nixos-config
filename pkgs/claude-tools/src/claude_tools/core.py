from __future__ import annotations

import fcntl
import hashlib
import json
import os
import re
import socket
import stat
import struct
import subprocess
import time
import tomllib
import uuid
from contextlib import ExitStack, contextmanager
from pathlib import Path

from claude_tools.errors import CoreError, Failed
from claude_tools.settings import Settings
from claude_tools.store import locked, read_json, write_json

REQUEST_TIMEOUT_S = 30
SETTLED = ("idle", "done")
ADDRESS = re.compile(r"t[1-9][0-9bcdfghjkmnpqrstvwxyz]*")


@contextmanager
def managed_start():
    with ExitStack() as stack:
        try:
            lock = stack.enter_context(Path("/run/nixos-upgrade-start.lock").open("rb"))
            fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
        except FileNotFoundError:
            pass
        except BlockingIOError as e:
            raise Failed("Upgrade or reboot in progress") from e
        if any(Path("/run", "nixos-upgrade-" + phase).exists() for phase in ("reboot", "activating")):
            raise Failed("Upgrade or reboot in progress")
        yield


def status(row: dict) -> str:
    if row.get("reported") and row.get("status") is None:
        return "idle"
    return (row.get("status") or {}).get("state") or "unknown"


def codex_launches() -> Path:
    runtime = Path(os.getenv("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}")
    return runtime / "claude-tools/codex"


def receipt_range(data: bytes) -> tuple[int, int]:
    # Linux POSIX record locks belong to the process across exec. Bind both
    # ends of the lock to the contents, so replacing or editing the file
    # cannot transfer an existing launch to a different home or terminal.
    start, length = struct.unpack("QQ", hashlib.sha256(data).digest()[:16])
    return start >> 2, (length >> 2) + 1


def register_codex() -> int:
    pid = os.getpid()
    folder = codex_launches()
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    for old in folder.glob("*.json"):
        owner = old.stem.split(":")
        if len(owner) == 3 and owner[1].isdecimal() and not Path(f"/proc/{owner[1]}").exists():
            old.unlink(missing_ok=True)
    env = {key: os.environ[key] for key in ("HC_TERMINAL_ID", "HC_TERMINAL_SOCKET")}
    env["CODEX_HOME"] = str(Path(os.getenv("CODEX_HOME") or Path.home() / ".codex").resolve())
    if "OSC7577_TOKEN" in os.environ:
        env["OSC7577_TOKEN"] = "present"
    data = json.dumps(env).encode()
    start, length = receipt_range(data)
    path = folder / f"{process_id(pid)}.json"
    output = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o400)
    with os.fdopen(output, "wb") as stream:
        stream.write(data)
        info = os.fstat(output)
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        if not os.path.samestat(info, os.fstat(fd)):
            raise CoreError("Codex launch record replaced")
        fcntl.lockf(fd, fcntl.LOCK_SH | fcntl.LOCK_NB, length, start)
        os.set_inheritable(fd, True)
    except BaseException:
        os.close(fd)
        raise
    return fd


def codex_launch(pid: int) -> dict[str, str]:
    identity = process_id(pid)
    path = codex_launches() / f"{identity}.json"
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as receipt:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_size > 65536:
                raise CoreError("Invalid Codex launch file")
            data = receipt.read(65537)
            if len(data) > 65536:
                raise CoreError("Invalid Codex launch file")
            start, length = receipt_range(data)
            # struct flock on the x86_64 Linux hosts.
            query = struct.pack("hhqqi4x", fcntl.F_WRLCK, os.SEEK_SET, start, length, 0)
            owner = struct.unpack("hhqqi4x", fcntl.fcntl(fd, fcntl.F_GETLK, query))
            if owner != (fcntl.F_RDLCK, os.SEEK_SET, start, length, pid) or process_id(pid) != identity:
                raise CoreError("Unverified Codex launch")
            env = json.loads(data)
    except (OSError, ValueError) as exc:
        raise CoreError("Cannot inspect Codex launch") from exc
    return validated_launch(env)


def validated_launch(env: object) -> dict[str, str]:
    required = ("CODEX_HOME", "HC_TERMINAL_ID", "HC_TERMINAL_SOCKET")
    if (not isinstance(env, dict) or env.keys() - {*required, "OSC7577_TOKEN"}
            or env.get("OSC7577_TOKEN", "present") != "present"
            or any(not isinstance(env.get(k), str) or not env[k] or "\0" in env[k] for k in required)
            or not Path(env["CODEX_HOME"]).is_absolute() or not Path(env["HC_TERMINAL_SOCKET"]).is_absolute()
            or not ADDRESS.fullmatch(env["HC_TERMINAL_ID"])):
        raise CoreError("Invalid Codex launch")
    return env


def flock_writers() -> dict[int, list[str]]:
    writers = {}
    for line in Path("/proc/locks").read_text().splitlines():
        fields = line.split()
        if fields[1:4] == ["FLOCK", "ADVISORY", "WRITE"]:
            inode = int(fields[5].rsplit(":", 1)[1])
            writers.setdefault(inode, []).append(fields[4])
    return writers


def codex_thread(pid: int, home: Path | None = None) -> str | None:
    try:
        if home is None:
            home = Path(codex_launch(pid)["CODEX_HOME"])
        locks = home / "thread-writer-locks"
        # Btrfs reports a subvolume device in stat and the superblock in
        # /proc/locks. Require a unique writer across devices and verify the
        # actual file conflicts with a shared lock before accepting its inode.
        writers = flock_writers()
        owned = {ino for ino, owners in writers.items() if str(pid) in owners}
        if not owned:
            return None
        held = set()
        for path in locks.glob("*.lock"):
            if not re.fullmatch(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}", path.stem):
                continue
            try:
                info = path.lstat()
            except FileNotFoundError:
                continue
            if info.st_ino not in owned or not stat.S_ISREG(info.st_mode):
                continue
            with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as candidate:
                if not os.path.samestat(os.fstat(candidate.fileno()), info):
                    raise CoreError("Codex lock changed")
                try:
                    fcntl.flock(candidate, fcntl.LOCK_SH | fcntl.LOCK_NB)
                except BlockingIOError:
                    if info.st_nlink != 1 or writers[info.st_ino] != [str(pid)]:
                        raise CoreError("Ambiguous Codex lock")
                    current = path.lstat()
                    if (current.st_nlink != 1 or not os.path.samestat(info, current)
                            or flock_writers().get(info.st_ino) != [str(pid)]):
                        raise CoreError("Codex writer changed")
                    held.add(path.stem)
        if len(held) > 1:
            raise CoreError("Codex holds multiple thread locks")
        return next(iter(held), None)
    except (OSError, KeyError, ValueError, IndexError) as exc:
        raise CoreError(f"Cannot inspect Codex process {pid}") from exc


def session_of(row: dict) -> str | None:
    labels = row.get("labels", {})
    pid = (row.get("foreground") or {}).get("pid")
    tag = labels.get("claude-tools.process", "")
    if pid and tag:
        try:
            child = int(tag.split(":")[1])
            if os.getpgid(child) == pid and tag == process_id(child):
                session = labels.get("claude-tools.session")
                if labels.get("claude-tools.kind") == "codex" and codex_thread(child) != session:
                    return None
                return session
        except (OSError, IndexError, ValueError, CoreError):
            return None
    return None


def process_id(pid: int) -> str:
    try:
        ticks = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[19]
        boot = Path("/proc/sys/kernel/random/boot_id").read_text().strip()
    except (OSError, IndexError) as e:
        raise CoreError(f"Cannot verify process {pid}") from e
    return f"{boot}:{pid}:{ticks}"


def identity(row: dict) -> tuple:
    return row["address"], row["created_ms"], row["pid"], row["labels"].get("claude-tools.owner")


class Stream:
    def __init__(self, path: Path):
        self.conn = socket.socket(socket.AF_UNIX)
        self.buffer = b""
        try:
            self.conn.settimeout(REQUEST_TIMEOUT_S)
            self.conn.connect(str(path))
            self.conn.sendall(b'{"jsonrpc":"2.0","id":1,"method":"events.subscribe","params":{}}\n')
            self.snapshot = self.receive(REQUEST_TIMEOUT_S)["result"]
        except (OSError, KeyError, CoreError) as e:
            self.close()
            raise CoreError("Core event subscription failed") from e

    def receive(self, timeout: float) -> dict:
        deadline = time.monotonic() + timeout
        while b"\n" not in self.buffer:
            left = deadline - time.monotonic()
            if left <= 0:
                return {}
            self.conn.settimeout(left)
            try:
                part = self.conn.recv(65536)
            except TimeoutError:
                return {}
            if not part:
                raise CoreError("Core event stream ended", "closed")
            self.buffer += part
        line, self.buffer = self.buffer.split(b"\n", 1)
        try:
            msg = json.loads(line)
        except ValueError as e:
            raise CoreError("Invalid event JSON") from e
        if not isinstance(msg, dict) or "error" in msg:
            raise CoreError("Invalid Core event response")
        return msg

    def close(self) -> None:
        self.conn.close()


class Core:
    def __init__(self, settings: Settings):
        self.session = settings.core_session.strip() or "default"
        if not re.fullmatch(r"[\w.-]+", self.session) or self.session in (".", ".."):
            raise Failed("Invalid HC_SESSION")
        runtime = settings.xdg_runtime or Path(f"/run/user/{os.getuid()}")
        self.socket = runtime / "herdr-core" / f"{self.session}.sock"
        config = Path(os.getenv("XDG_CONFIG_HOME") or settings.home / ".config") / "herdr-core/config.toml"
        try:
            override = tomllib.loads(config.read_text()).get("socket")
        except FileNotFoundError:
            override = None
        except (OSError, ValueError) as e:
            raise Failed("Cannot verify the Core configuration") from e
        own = str(self.socket)
        # Ovis starts a lost Core with HC_SOCKET set to this path, and Core passes it on to every terminal.
        if (override is not None or settings.core_socket not in ("", own)
                or os.getenv("HC_TERMINAL_SOCKET", own) != own):
            raise Failed("Ambiguous Core endpoint. Clear socket overrides and select HC_SESSION.")
        self.env = dict(os.environ, HC_SESSION=self.session)
        for key in ("HC_TERMINAL_ID", "HC_TERMINAL_SOCKET", "HC_SOCKET"):
            self.env.pop(key, None)
        self.hc = settings.hc
        self.state = settings.state / "limit-switch" / self.session
        self.caller = settings.terminal
        self.targets: dict[str, tuple] = {}
        self.pinned: dict[str, tuple] = {}

    def records(self) -> list[dict]:
        self.server_id()
        with socket.socket(socket.AF_UNIX) as sock:
            sock.settimeout(REQUEST_TIMEOUT_S)
            sock.connect(str(self.socket))
            sock.sendall(b'{"jsonrpc":"2.0","id":1,"method":"terminal.list","params":{}}\n')
            with sock.makefile("rb") as f:
                response = json.loads(f.readline())
        return [r for r in response["result"]["terminals"] if "/" not in r["address"] and r["state"] == "live"]

    def server_id(self) -> str:
        with socket.socket(socket.AF_UNIX) as conn:
            conn.settimeout(REQUEST_TIMEOUT_S)
            try:
                conn.connect(str(self.socket))
                pid, uid, _ = struct.unpack("3i", conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
            except OSError as e:
                raise CoreError(f"Cannot reach Core session {self.session}") from e
            if uid != os.getuid() or Path(f"/proc/{pid}/exe").resolve().name != "herdr-core":
                raise CoreError("Unexpected Core owner")
            return process_id(pid)

    def execute(self, *args: str, timeout: float = REQUEST_TIMEOUT_S, raw: bool = False):
        try:
            p = subprocess.run([self.hc, *args], env=self.env, capture_output=True, text=True, timeout=timeout, check=False)
        except (OSError, subprocess.TimeoutExpired) as e:
            raise CoreError(f"hc {args[0]} did not complete") from e
        if raw and p.returncode == 0:
            return p.stdout
        try:
            data = json.loads(p.stderr if p.returncode else p.stdout)
        except ValueError as e:
            raise CoreError(f"hc {args[0]} returned invalid JSON") from e
        if not isinstance(data, dict):
            raise CoreError(f"Unexpected hc {args[0]} response")
        if p.returncode:
            kind = (data.get("error") or {}).get("kind")
            if p.returncode == 3 and kind == "not_found" and args[0] == "get":
                return None
            raise CoreError(f"hc {args[0]} failed ({kind or p.returncode})", kind)
        return data

    def get(self, target: str) -> dict | None:
        if not target or "/" in target:
            raise CoreError("Expected a local Core terminal")
        row = self.execute("get", target, "--json")
        if row is not None and (not ADDRESS.fullmatch(row["address"]) or target not in (row["address"], row["name"])):
            raise CoreError("Core returned another terminal")
        return row

    def live(self, target: str) -> dict:
        row = self.get(target)
        if not row or row["state"] != "live" or not row["pid"]:
            raise CoreError(f"{target} has no live program")
        return row

    def ensure_server(self, log) -> str:
        self.execute("ls", "--json")
        return self.server_id()

    def agents(self) -> list[dict]:
        rows = self.execute("ls", "--json")["terminals"]
        return [row for item in rows if "/" not in item["address"] and item["state"] == "live"
                if (row := self.get(item["address"])) and row["state"] == "live"]

    def pin(self, row: dict) -> None:
        if not row["pid"] or row["state"] != "live":
            raise CoreError("Cannot own a terminal without a live shell")
        self.pinned[row["address"]] = (self.server_id(), identity(row), process_id(row["pid"]))

    def bind_agent(self, row: dict, pid: int, *, initial: bool = False) -> str | None:
        address = row["address"]
        session = session_of(row)
        labels = row["labels"]
        if not session and initial and not labels.get("claude-tools.session"):
            if labels.get("claude-tools.launch-process") != process_id(pid):
                raise CoreError("No verified launch for the foreground process")
        elif not session or labels.get("claude-tools.process") != process_id(pid):
            raise CoreError("No verified conversation for the foreground process")
        self.targets.setdefault(address, (process_id(pid), session, labels["claude-tools.kind"]))
        return session_of(self.checked(address, pid))

    def checked(self, address: str, foreground: int | None = None) -> dict:
        row = self.live(address)
        if self.pinned.get(address) != (self.server_id(), identity(row), process_id(row["pid"])):
            raise CoreError(f"Core or shell changed for {address}")
        if foreground is not None:
            target = self.targets.get(address)
            if target:
                labels = row["labels"]
                observed = (process_id(foreground), session_of(row), labels.get("claude-tools.kind"))
                if target != observed:
                    if (target != (observed[0], None, "opencode") or observed[2] != "opencode"
                            or not observed[1] or labels.get("claude-tools.process") != observed[0]
                            or labels.get("claude-tools.launch-process") != observed[0]):
                        raise CoreError("The foreground conversation changed")
                    self.targets[address] = observed
            try:
                group = os.getpgid(foreground)
                tpgid = int(Path(f"/proc/{row['pid']}/stat").read_text().rsplit(")", 1)[1].split()[5])
            except (OSError, ValueError, IndexError) as e:
                raise CoreError(f"Cannot confirm foreground for {address}") from e
            if group != tpgid or group != (row.get("foreground") or {}).get("pid") or group == row["pid"]:
                raise CoreError(f"Foreground changed for {address}")
        return row

    def screen(self, target: str, lines: int = 0) -> str:
        return self.execute("read", target, "--lines", str(lines), raw=True)

    def keys(self, address: str, pid: int, *keys: str) -> None:
        self.checked(address, pid)
        self.execute("keys", "--json", address, *keys)

    def send(self, address: str, text: str, pid: int | None = None, *,
             shell_wait: float = 0, settled: bool = False) -> dict:
        deadline = time.monotonic() + shell_wait
        while True:
            row = self.checked(address, pid)
            if pid is not None or shell_ready(row):
                break
            if time.monotonic() >= deadline:
                raise CoreError("Cannot type into a busy terminal")
            time.sleep(0.25)
        condition = ["--if", "settled"] if settled else []
        return self.execute("send", "--json", address, *condition, "--", text, timeout=90)

    def launch_path(self, name: str) -> Path:
        if not isinstance(name, str) or not re.fullmatch(r"[a-z][a-z0-9_-]{0,31}", name):
            raise Failed("Invalid launch name")
        return self.state / "launches" / f"{name}.json"

    def launch(self, row: dict) -> dict:
        launch = read_json(self.launch_path(row["name"]))
        if (launch.get("address") != row["address"] or launch.get("created_ms") != row["created_ms"]
                or not launch.get("task") or launch["task"] != row["labels"].get("claude-tools.owner")):
            raise Failed("The launch record does not match this terminal")
        return launch

    def report(self, row: dict, action: str, **fields) -> dict:
        launch = self.launch(row)
        if launch["action"] in ("finished", "stopped") and action not in ("stopped", "finished"):
            raise Failed("A finished task cannot receive new work")
        history = launch.setdefault("events", [])
        history.append({k: launch[k] for k in ("action", "run", "event", "changed", "notification", "episode", "turn")
                        if k in launch})
        launch.update(fields, action=action, event=uuid.uuid4().hex, changed=time.time())
        write_json(self.launch_path(row["name"]), launch)
        return launch

    @managed_start()
    def create(self, name: str, cwd: Path, kind: str, space: str | None = None,
               role: str = "worker", parent: str = "", background: bool = True) -> dict:
        project = "maintenance" if role == "maintenance" else project_key(cwd)
        with locked(self.state / "placement.lock"):
            existing = self.agents()
            if any(r["name"] == name for r in existing):
                raise Failed(f"{name} is already live")
            spaces = {r["labels"].get("herdr.space") for r in existing
                      if r["labels"].get("claude-tools.project") == project}
            saved = self.state / "spaces" / f"{project}.json"
            if not spaces and saved.exists():
                spaces.add(read_json(saved).get("space"))
            if len(spaces) > 1 or None in spaces or (spaces and space and space not in spaces):
                raise Failed("Ambiguous project spaces")
            space = space or next(iter(spaces), f"project-{project}")
            if not re.fullmatch(r"[\w.-]+", space):
                raise Failed("Invalid space label")
            parent_id = ""
            if parent:
                parent_task = self.launch(self.live(parent))
                if parent_task["action"] in ("finished", "stopped"):
                    raise Failed("Parent task has ended")
                parent_id = parent_task["task"]
            if role == "reviewer" and not parent_id:
                raise Failed("A managed reviewer needs --parent")
            labels = {"herdr.space": space, "herdr.tab": uuid.uuid4().hex,
                      "ovis.workspace": cwd.name if space.startswith("project-") else space,
                      "ovis.tab": f"{'OpenCode' if kind == 'opencode' else kind.capitalize()} · {name}", "claude-tools.owner": uuid.uuid4().hex,
                      "claude-tools.project": project, "claude-tools.kind": kind, "claude-tools.role": role}
            if parent:
                labels["claude-tools.parent"] = parent
                labels["claude-tools.parent-id"] = parent_id
            flags = [arg for k, v in labels.items() for arg in ("--label", f"{k}={v}")]
            created = self.execute("run", "--bg", "--keep", "--no-parent", "--name", name,
                                   "--cwd", str(cwd), *flags, "--json")
            row = self.live(created["address"])
            if row["name"] != name or not labels.items() <= row["labels"].items():
                raise CoreError("Created terminal did not retain ownership")
            self.pin(row)
            write_json(self.launch_path(name),
                       {"address": row["address"], "created_ms": row["created_ms"], "labels": labels,
                        "shell": process_id(row["pid"]), "cwd": str(cwd), "role": role,
                        "task": labels["claude-tools.owner"], "parent": parent_id, "project": project,
                        "run": uuid.uuid4().hex, "event": uuid.uuid4().hex, "action": "starting",
                        "background": background, "changed": time.time()})
            write_json(saved, {"space": space})
            return row

    def attach(self, original: dict) -> None:
        address = original["address"]
        if identity(self.checked(address)) != identity(original):
            raise Failed("Terminal changed before attach")
        try:
            subprocess.run([self.hc, "attach", address], env=self.env, check=True)
        except (OSError, subprocess.CalledProcessError) as e:
            raise Failed(f"Agent started. Attach separately with hc attach {address}") from e

    def close(self, original: dict) -> None:
        address = original["address"]
        row = self.get(address)
        if not row or identity(row) != identity(original) or not row["labels"].get("claude-tools.owner"):
            raise CoreError("Refusing to remove another terminal")
        if row["state"] == "live":
            if not shell_ready(self.checked(address)):
                raise CoreError("Another process occupies the terminal")
            self.execute("kill", address, "--json")
            row = self.get(address)
        if not row or row["state"] != "finished" or identity(row) != identity(original):
            raise CoreError("Terminal exit not confirmed")
        self.execute("rm", address, "--json")


def shell_ready(row: dict) -> bool:
    pid = row["pid"]
    if not isinstance(pid, int) or pid < 1:
        return False
    proc = Path(f"/proc/{pid}")
    try:
        stat = (proc / "stat").read_text().rsplit(")", 1)[1].split()
        shell = (proc / "exe").resolve(strict=True).name
        return (proc.stat().st_uid == os.getuid() and shell in ("sh", "bash", "zsh", "fish", "dash")
                and int(stat[5]) == pid and (row.get("foreground") or {}).get("pid", pid) == pid
                and not (proc / "task" / str(pid) / "children").read_text().strip())
    except (OSError, ValueError, IndexError):
        return False


def project_key(cwd: Path) -> str:
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    p = subprocess.run(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], cwd=cwd,
                       env=env, capture_output=True, text=True, check=False)
    root = Path(p.stdout.strip()) if p.returncode == 0 else cwd
    return hashlib.sha256(os.fsencode(root.resolve())).hexdigest()[:24]
