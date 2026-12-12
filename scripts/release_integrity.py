"""Release artifact budgets and read-only exact-revision smoke checks."""
import argparse
import hashlib
import json
import pathlib
import time
import urllib.parse
import urllib.request
import gzip

MANIFEST = "release-manifest.json"
CRITICAL = ("index.html", "flutter_bootstrap.js", "main.dart.js")
RAW_BUDGET = 100 * 1024 * 1024
GZIP_BUDGET = 30 * 1024 * 1024
JS_BUDGET = 10 * 1024 * 1024


def digest(data):
    return hashlib.sha256(data).hexdigest()


def create(root, revision):
    root = pathlib.Path(root)
    files = {}
    compressed = 0
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.relative_to(root).as_posix() == MANIFEST:
            continue
        data = path.read_bytes()
        files[path.relative_to(root).as_posix()] = {"size": len(data), "sha256": digest(data)}
        compressed += len(gzip.compress(data, compresslevel=6, mtime=0))
    if any(name not in files for name in CRITICAL):
        raise ValueError("Missing critical release assets")
    raw = sum(item["size"] for item in files.values())
    if raw > RAW_BUDGET or compressed > GZIP_BUDGET or files["main.dart.js"]["size"] > JS_BUDGET:
        raise ValueError(f"Release budget exceeded: raw={raw}, gzip={compressed}")
    manifest = {"revision": revision, "files": files, "rawBytes": raw, "gzipEstimateBytes": compressed}
    data = (json.dumps(manifest, sort_keys=True, separators=(",", ":")) + "\n").encode()
    (root / MANIFEST).write_bytes(data)
    print(f"Release budget: raw={raw}, gzip={compressed}, files={len(files)}")
    return digest(data)


def fetch(base, path, revision):
    url = urllib.parse.urljoin(base.rstrip("/") + "/", path)
    if urllib.parse.urlsplit(url).scheme != "https":
        raise ValueError("Production smoke requires HTTPS")
    url += "?release=" + urllib.parse.quote(revision) + "&nonce=" + str(time.time_ns())
    request = urllib.request.Request(url, headers={"Cache-Control": "no-cache", "User-Agent": "BoxMatch-release-verifier"})
    with urllib.request.urlopen(request, timeout=20) as response:
        if urllib.parse.urlsplit(response.geturl()).scheme != "https":
            raise ValueError("Unsafe smoke redirect")
        return response.read(120 * 1024 * 1024)


def verify_pages(base, revision, expected_digest):
    data = fetch(base, MANIFEST, revision)
    if digest(data) != expected_digest:
        raise ValueError("Manifest does not match the uploaded artifact")
    manifest = json.loads(data)
    if manifest["revision"] != revision:
        raise ValueError("Unexpected frontend revision")
    for name in CRITICAL:
        content = fetch(base, name, revision)
        expected = manifest["files"][name]
        if len(content) != expected["size"] or digest(content) != expected["sha256"]:
            raise ValueError("Critical asset mismatch: " + name)


def verify_api(base, revision):
    health = json.loads(fetch(base, "health", revision))
    if health.get("ok") is not True or health.get("revision") != revision:
        raise ValueError("Backend revision not ready")


def retry(action, attempts):
    for index in range(attempts):
        try:
            action()
            print("Exact release revision verified")
            return
        except (OSError, ValueError, KeyError):
            print(f"Release not ready ({index + 1}/{attempts})")
            if index + 1 == attempts:
                raise RuntimeError("Release verification failed") from None
            time.sleep(20)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["create", "pages", "api"])
    parser.add_argument("target")
    parser.add_argument("revision")
    parser.add_argument("--digest")
    parser.add_argument("--output")
    args = parser.parse_args()
    if args.mode == "create":
        checksum = create(args.target, args.revision)
        if args.output:
            with open(args.output, "a", encoding="utf-8") as output:
                output.write("manifest_digest=" + checksum + "\n")
    elif args.mode == "pages":
        if not args.digest:
            parser.error("--digest required")
        retry(lambda: verify_pages(args.target, args.revision, args.digest), 8)
    else:
        retry(lambda: verify_api(args.target, args.revision), 30)


if __name__ == "__main__":
    main()
