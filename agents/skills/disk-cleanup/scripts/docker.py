"""Rows for Docker images, volumes, build cache, and containers."""

import datetime
import functools
import hashlib
import json
import os
import re
import shutil
import subprocess
import time
from collections.abc import Callable
from typing import NamedTuple

from activity import session_mentions
from config import FLOOR, RECENT, SCAN, SNAPSHOT_IMAGES, WORK_CONTAINERS
from holders import inside
from layers import LayerIndex, group_rows, shares
from measure import du_size
from rows import CommandError, Row, day, run


def si_bytes(text: str) -> int:
    """Bytes in a size docker prints, such as "41.6MB"; docker uses SI units."""
    m = re.match(r"([\d.]+)\s*([kMGT]?B)", text)
    return int(float(m.group(1)) * {"B": 1, "kB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12}[m.group(2)]) if m else 0


# Docker keeps its data in its root directory (`docker info`), whose files belong to root, or to
# subordinate uids for rootless Docker, so FIEMAP cannot estimate it.
BOUND_NOTE = ("A Docker or Podman build cache, volume, or container row shows the engine's own size, an upper "
              "bound: two Docker build cache prunes dropped `df` by 0.58 and 0.67 of it.")
ANONYMOUS = "com.docker.volume.anonymous"
CONTENT_STORE = "containerd/daemon/io.containerd.content.v1.content/blobs/sha256"
# Where the Docker CLI looks with no DOCKER_HOST or context, then where rootless Docker listens:
# https://docs.docker.com/reference/cli/docker/#environment-variables and
# https://docs.docker.com/engine/security/rootless/tips/
ROOTFUL_SOCKET = "/var/run/docker.sock"
ROOTLESS_SOCKET = f"{os.environ.get('XDG_RUNTIME_DIR') or f'/run/user/{os.getuid()}'}/docker.sock"


def docker_host() -> str | None:
    """The endpoint the Docker CLI would use, or None when it would use a socket that does not exist.

    A bare `docker context inspect` resolves DOCKER_HOST, DOCKER_CONTEXT, and
    a context saved by `docker context use` as the CLI does. Without them it
    names ROOTFUL_SOCKET, so a rootless daemon over `ssh`, where
    XDG_RUNTIME_DIR is empty, needs the fallback to ROOTLESS_SOCKET.
    """
    host = run(["docker", "context", "inspect", "--format", "{{.Endpoints.docker.Host}}"]).strip()
    if host != f"unix://{ROOTFUL_SOCKET}" or os.path.exists(ROOTFUL_SOCKET):
        return host
    return f"unix://{ROOTLESS_SOCKET}" if os.path.exists(ROOTLESS_SOCKET) else None


class Engine(NamedTuple):
    host: str | None
    root: str | None
    source: Callable[[], list[Row]]


def docker() -> Engine:
    """Pin every later docker command to one local endpoint, and read the daemon's root directory."""
    def unmeasured(reason: str) -> Callable[[], list[Row]]:
        return lambda: [Row("Docker", "look", reason)]
    if not shutil.which("docker"):
        return Engine(None, None, list)
    try:
        host = docker_host()
    except CommandError as e:
        return Engine(None, None, unmeasured(str(e)))
    if host is None:
        return Engine(None, None, unmeasured(f"no daemon answers at `{ROOTFUL_SOCKET}` or `{ROOTLESS_SOCKET}`; "
                                             "not measured"))
    if not host.startswith("unix://"):
        return Engine(host, None, unmeasured(f"`{host}` is not a local socket; not measured"))
    os.environ["DOCKER_HOST"] = host
    os.environ.pop("DOCKER_CONTEXT", None)
    try:
        root = run(["docker", "info", "--format", "{{.DockerRootDir}}"]).strip()
    except CommandError as e:
        return Engine(host, None, unmeasured(str(e)))
    return Engine(host, root, lambda: docker_rows(root))


def engine_root_rows(sizes: dict[str, int], root: str, engine: str = "Docker") -> list[Row]:
    """Take the engine root's bytes out of every scanned size; one leave row holds them when they reach the floor.

    `du -x` counted them only when the root is on the filesystem of the scan root that holds it.
    """
    try:
        b = du_size(root)
    except CommandError:
        b = 0
    top = next(t for t in SCAN if inside(root, t))
    if os.lstat(root).st_dev == os.lstat(top).st_dev:
        for path in list(sizes):
            if inside(path, root):
                del sizes[path]
            elif inside(root, path):
                sizes[path] -= b
    return [Row(root, "leave", f"{engine}'s data; the {engine} rows measure it", alloc=b)] if b >= FLOOR else []


def docker_rows(root: str) -> list[Row]:
    """Rows for Docker images, volumes, build cache, and containers.

    The survey reads only local state; remove.py asks each registry before a
    pulled image goes.
    """
    return [*image_rows(root), *volume_rows(), *build_cache_rows(), *container_rows(), *stopped_container_rows()]


def docker_api(path: str) -> object:
    return json.loads(run(["curl", "-sf", "--unix-socket", os.environ["DOCKER_HOST"].removeprefix("unix://"),
                           f"http://docker{path}"]))


def blob_sizes(root: str, image: dict, unpacked: list[int]) -> list[int]:
    """The compressed size of each layer, base first, from the manifest in containerd's content store.

    Under rootful Docker the manifest belongs to root, so each layer's
    unpacked size is scaled by the image's content to unpacked ratio instead.
    """
    manifest = next((m for m in image.get("Manifests") or [] if m["Kind"] == "image" and m["Available"]), None)
    if manifest is None:
        return [0] * len(unpacked)
    try:
        with open(os.path.join(root, CONTENT_STORE, manifest["ID"].removeprefix("sha256:"))) as f:
            blobs = [layer["size"] for layer in json.load(f)["layers"]]
        if len(blobs) == len(unpacked):
            return blobs
    except (OSError, ValueError, KeyError, TypeError):
        pass
    ratio = manifest["Size"]["Content"] / max(manifest["ImageData"]["Size"]["Unpacked"], 1)
    return [round(b * ratio) for b in unpacked]


def layer_index(root: str, images: list[dict]) -> LayerIndex:
    """Docker's layer graph from each image's layers and history; raise ValueError when they do not line up.

    `docker system df` prints an image's UniqueSize, which leaves out every
    layer two images share, even when both go. The API names an image's
    layers by diff id, base first, and its history lists the steps newest
    first, one step with a size above 0 for each layer; that size is the
    unpacked snapshot. The containerd image store also keeps each layer's
    compressed blob (blob_sizes). A layer is keyed by the chain of diff ids
    up to it, as containerd's chain id is.
    """
    parent, size, tops = {}, {}, {}
    try:
        for i in images:
            diff_ids = docker_api(f"/images/{i['Id']}/json")["RootFS"].get("Layers") or []
            unpacked = [h["Size"] for h in reversed(docker_api(f"/images/{i['Id']}/history")) if h["Size"] > 0]
            if len(unpacked) != len(diff_ids):
                raise ValueError(f"the history of `{i['Id'][7:19]}` has {len(unpacked)} sized steps "
                                 f"for {len(diff_ids)} layers")
            below = None
            for diff_id, b, blob in zip(diff_ids, unpacked, blob_sizes(root, i, unpacked), strict=True):
                layer = hashlib.sha256(f"{below} {diff_id}".encode()).hexdigest() if below else diff_id
                parent[layer], size[layer], below = below, b + blob, layer
            tops[i["Id"]] = (below,) if below else ()
    except (CommandError, KeyError, TypeError, AttributeError) as e:
        raise ValueError(f"the image API answered without the expected fields ({e!r})") from e
    return LayerIndex(parent, size, tops, dict.fromkeys(tops, 0))


def image_rows(root: str) -> list[Row]:
    """Unused pulled and untagged images as delete groups, and every other unused image as a look row.

    An image is pulled when its index lists a platform whose content is not
    here, which only a pull leaves; a local build has every manifest it
    lists. A single-platform pull looks like a local build and lands on look.
    This host uses the containerd image store, where an untagged image's
    references are all `repo@digest`, `docker images` shows it as
    `repo:<none>`, and `docker image prune` keeps it, so rows name each image
    by reference: its first tag, else `repo@digest`.

    An untagged image with a registry digest, made RECENT or longer ago,
    goes in group:docker-untagged unless a running agent named it; nothing
    refers to it by name, and remove.py asks the registry for its digest
    first. An untagged image without a digest has no registry copy, so it
    stays on look. A delete entry's size is its share of what removing both
    groups frees; a look row's size is its share of what removing every
    unused image frees.
    """
    containers = {i["ID"]: int(i["Containers"] or 0) for i in docker_df()["Images"] or []}
    images = docker_api("/images/json?manifests=1")
    pulled, untagged, builds = {}, {}, []
    for i in images:
        if containers.get(i["Id"], 1):
            continue
        ref = next(iter(i.get("RepoTags") or i.get("RepoDigests") or []), i["Id"][7:19])
        if untagged_image(i) and i.get("RepoDigests") and 0 < i["Created"] <= time.time() - RECENT:
            untagged[ref] = i
        elif any(not m["Available"] for m in i.get("Manifests") or []):
            pulled[ref] = i["Id"]
        else:
            builds.append((ref, i))
    named = session_mentions([*untagged, *(ref for ref, _ in builds)])
    old = {ref: i["Id"] for ref, i in untagged.items() if ref not in named}
    newer = newer_snapshots(images)
    try:
        index = layer_index(root, images)
        unused = [*pulled.values(), *(i["Id"] for i in untagged.values()), *(i["Id"] for _, i in builds)]
        look_parts, parts = shares(index, unused), shares(index, [*pulled.values(), *old.values()])
    except ValueError as e:
        return [Row("Docker images", "look", f"the layer graph could not be read ({e}); not measured")]
    rows = group_rows(parts, [
        ("group:docker-images", "docker-image", pulled, "unused pulled images; `docker pull` brings each back"),
        ("group:docker-untagged", "docker-untagged", old,
         ("untagged images no container uses, made 24+ h ago; nothing names them, "
          "and a pull by digest brings each back"))])
    rows += [Row(f"Docker image `{ref}`", "look",
                 f"untagged image made {day(i['Created'])}; no container uses it; {named[ref]}",
                 alloc=look_parts[i["Id"]])
             for ref, i in untagged.items() if ref in named]
    rows += [Row(f"Docker image `{ref}`", "look", build_evidence(ref, i, named.get(ref), newer.get(ref)),
                 alloc=look_parts[i["Id"]])
             for ref, i in builds]
    return rows


def untagged_image(image: dict) -> bool:
    return all("@" in ref for ref in image.get("RepoTags") or [])


@functools.cache
def docker_df() -> dict:
    """`docker system df -v`: Images, Containers, Volumes, and BuildCache."""
    return json.loads(run(["docker", "system", "df", "-v", "--format", "{{json .}}"]))


def dangling_volumes() -> set[str]:
    return set(run(["docker", "volume", "ls", "-q", "-f", "dangling=true"]).split())


def created(volume: dict) -> float:
    return datetime.datetime.fromisoformat(volume["CreatedAt"]).timestamp()


def snapshot_project(ref: str) -> str | None:
    """The project a snapshot image belongs to, from a name such as `snap-<project>-<hash>:latest`, else None."""
    name = ref.partition(":")[0].partition("@")[0]
    if not name.startswith(tuple(SNAPSHOT_IMAGES)) or "-" not in name.partition("-")[2]:
        return None
    return name.partition("-")[2].rpartition("-")[0]


def newer_snapshots(images: list[dict]) -> dict[str, int]:
    """For each snapshot image, in use or not, how many snapshots of the same project were made after it."""
    made = {ref: (snapshot_project(ref), i["Created"], i["Id"]) for i in images for ref in i.get("RepoTags") or []
            if snapshot_project(ref)}
    return {ref: len({image for p, t, image in made.values() if p == project and t > at})
            for ref, (project, at, _) in made.items()}


def build_evidence(ref: str, image: dict, named: str | None, newer: int | None = None) -> str:
    """What decides whether a local build can go, for Omer to check by hand.

    A work container starts from its project's newest snapshot image and
    from the base image when none is left, so an older snapshot serves only a
    container that still exists, and `docker rmi` refuses an image a container uses.
    """
    labels = image.get("Labels") or {}
    tag = ref.rpartition(":")[2] if "@" not in ref else ""
    if newer is not None:
        kind = next(v for k, v in SNAPSHOT_IMAGES.items() if ref.startswith(k))
        source = (f"{kind}; {newer} newer snapshot{'s' * (newer != 1)} of its project exist{'s' * (newer == 1)}, "
                  "so nothing new starts from it" if newer else
                  f"{kind}, the newest of its project; without it the next one starts from the base image")
    elif project := labels.get("com.docker.compose.project"):
        source = f"compose project `{project}` service `{labels.get('com.docker.compose.service')}` rebuilds it"
    elif re.fullmatch(r"[0-9a-f]{7,40}", tag):
        source = f"its tag is commit `{tag[:8]}`; it can go when that commit is on `origin`"
    else:
        source = "check that a script or CI rebuilds it"
    return "; ".join([f"local build of {day(image['Created'])}", source, "no container uses it",
                      named or "no running agent named it in 24 h", "`docker rmi` by hand"])


def volume_group_rows(engine: str, old: dict[str, int], young: dict[str, int]) -> list[Row]:
    """The delete group of old orphaned anonymous volumes and the look group of young ones."""
    rows = []
    if old:
        rows.append(Row(f"group:{engine}-volumes", "delete",
                        "anonymous volumes no container uses, created 24+ h ago; nothing attaches them again",
                        how=f"{engine}-volume", members=old, alloc=sum(old.values()), frees=sum(old.values()),
                        bound=True))
    if young:
        rows.append(Row(f"group:{engine}-volumes-recent", "look",
                        "anonymous volumes no container uses, created within 24 h; work may still use them",
                        how=f"{engine}-volume", members=young, alloc=sum(young.values())))
    return rows


def container_group_rows(engine: str, old: dict[str, int]) -> list[Row]:
    """The delete group of containers that exited 24+ h ago."""
    if not old:
        return []
    return [Row(f"group:{engine}-containers", "delete",
                "containers that exited 24+ h ago; the command that made each makes a new one, "
                "but files written inside the container do not come back",
                how=f"{engine}-container", members=old, alloc=sum(old.values()), frees=sum(old.values()),
                bound=True)]


def volume_rows() -> list[Row]:
    """Old orphaned anonymous volumes on delete, young ones on look, named volumes on leave.

    An anonymous volume belongs to the container that made it; once that
    container is gone, no compose file can attach it again. The 78 removed
    on 28-09-2026 held test Postgres data, node_modules, and docker-in-docker
    state. A named volume holds a compose project's data.
    """
    names = run(["docker", "volume", "ls", "-q"]).split()
    if not names:
        return []
    sizes = {v["Name"]: si_bytes(v["Size"]) for v in docker_df()["Volumes"] or []}
    dangling = dangling_volumes()
    old, young, kept, projects = {}, {}, 0, set()
    for v in json.loads(run(["docker", "volume", "inspect", *names])):
        labels, name = v.get("Labels") or {}, v["Name"]
        if ANONYMOUS not in labels:
            kept += sizes.get(name, 0)
            projects.add(labels.get("com.docker.compose.project") or name)
        elif name in dangling:
            (young if time.time() - created(v) < RECENT else old)[name] = sizes.get(name, 0)
    rows = volume_group_rows("docker", old, young)
    if projects:
        shown = ", ".join(f"`{p}`" for p in sorted(projects)[:3])
        more = f", and {len(projects) - 3} more" if len(projects) > 3 else ""
        rows.append(Row("Docker named volumes", "leave", f"data for {shown}{more}", alloc=kept))
    return rows


def build_cache_rows() -> list[Row]:
    """Build cache records the 24 h prune can free; `docker builder prune` runs after the image rows.

    remove.py prunes with `--filter until=24h`. BuildKit keeps a record in
    use, one used within that window, and every record such a record builds
    on, its `Parent` chain. A record never used counts as old. A shared
    record frees nothing while an image holds it, so it does not count, as in
    Docker's own Reclaimable. On 29-10-2026, counting every old record gave
    11.3 GiB while the prune freed 0.36 GB, because recent records built on
    old ones. Records shared with a removed image only become reclaimable
    after the image goes, which freed another 8.5 GB on 28-09-2026, so
    remove.py runs this row last.
    """
    now, records = time.time(), docker_df()["BuildCache"] or []
    kept = [r["ID"] for r in records if r["InUse"] == "true"
            or (r.get("LastUsedAt") and now - buildkit_time(r["LastUsedAt"]) < RECENT)]
    parents = {r["ID"]: [p for p in (r.get("Parent") or "").split(",") if p] for r in records}
    held, stack = set(kept), kept
    while stack:
        for p in parents.get(stack.pop(), []):
            if p not in held:
                held.add(p)
                stack.append(p)
    b = sum(si_bytes(r["Size"]) for r in records if r["ID"] not in held and r["Shared"] != "true")
    if b < FLOOR:
        return []
    return [Row("Docker build cache", "delete",
                "the next build; records used within 24 h and what they build on stay, "
                "and more becomes reclaimable after images go",
                how="docker-builder", alloc=b, frees=b, bound=True)]


def buildkit_time(text: str) -> float:
    """Seconds since the epoch from a time such as `2026-10-23 11:24:26.37115936 +0000 UTC`."""
    return datetime.datetime.fromisoformat(text.removesuffix(" UTC").replace(" +", "+")).timestamp()


def container_rows() -> list[Row]:
    names = run(["docker", "ps", "--format", "{{.Names}}"]).split()
    return [Row("Running containers", "leave", "in use: " + ", ".join(names))] if names else []


def stopped_container_rows() -> list[Row]:
    """Containers that exited RECENT or longer ago, as one delete group, and work containers as a look group.

    `docker rm` takes the container's own layer, the files it wrote outside
    its volumes; its volumes stay. A work container (WORK_CONTAINERS, by name
    prefix) keeps a repository checkout in that layer, so it never goes on
    delete, whether it exited, was only created, or is dead; a paused one
    still has its processes and counts as running: on devbox on 15-12-2026, 6 of 35 exited Amp orbs held a dirty
    tree, a stash, or up to 19 unpushed commits.
    """
    stopped = {c["Names"]: si_bytes(c["Size"] or "0B") for c in docker_df()["Containers"] or []
               if c["State"] in ("exited", "created", "dead")}
    work = {n: b for n, b in stopped.items() if n.startswith(tuple(WORK_CONTAINERS))}
    exited = {c["Names"]: stopped[c["Names"]] for c in docker_df()["Containers"] or []
              if c["State"] == "exited" and c["Names"] not in work}
    rows = []
    if exited:
        old = {n: exited[n] for n, done in finished(list(exited)).items()
               if n in exited and time.time() - done >= RECENT}
        rows += container_group_rows("docker", old)
    return rows + work_container_rows("docker", work)


def work_container_rows(engine: str, work: dict[str, int]) -> list[Row]:
    """The look group of stopped work containers."""
    if not work:
        return []
    kinds = " or ".join(sorted({v for k, v in WORK_CONTAINERS.items() if any(n.startswith(k) for n in work)}))
    return [Row(f"group:{engine}-work-containers", "look",
                f"stopped containers that each hold a checkout ({kinds}), which can carry uncommitted or "
                f"unpushed work; check the git state inside each, then `{engine} rm` by hand",
                how=f"{engine}-container", members=work, alloc=sum(work.values()))]


def finished(names: list[str]) -> dict[str, float]:
    """When each named container exited, in seconds since the epoch.

    `docker inspect` exits 1 when one name is gone since `docker system df`
    and still prints the others; a missing one stays out.
    """
    out = subprocess.run(["docker", "inspect", "--format", "{{.Name}} {{.State.FinishedAt}}", "--", *names],
                         capture_output=True, text=True, check=False).stdout
    return {n.lstrip("/"): datetime.datetime.fromisoformat(t).timestamp()
            for n, t in (line.split(" ", 1) for line in out.splitlines())}
