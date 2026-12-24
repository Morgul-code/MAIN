"""Manage isolated synthetic devices without configuring any shared trust or real identity."""
import argparse
import contextlib
import http.client
import os
from pathlib import Path
import shutil
import signal
import ssl
import subprocess
import sys
import tempfile
import threading

sys.dont_write_bytecode = True
from m3_gateway import Gateway

PROJECT = Path(__file__).resolve().parents[1]
BUILD = PROJECT / ".build"
BUNDLE = PROJECT / "MAIN.app/Contents"
APP = BUNDLE / "MacOS/MAIN"
SERVER = BUNDLE / "Helpers/MAINServer"
LAB = BUILD / "m3-lab"


def host(root, *args):
    subprocess.run([SERVER, *args], cwd=root, check=True, timeout=12)


def provision(root, source=None, previous=False):
    if source is not None:
        # Cold restore. The independent deletion witness stays in place.
        (root / "backups").mkdir(mode=0o700)
        files = [p for p in (source / "backups").glob("*.mainbackup") if (".previous." in p.name) == previous]
        if len(files) != 1 or files[0].is_symlink():
            raise SystemExit("Нет выбранного поколения копии")
        shutil.copyfile(files[0], root / "backups" / files[0].name.replace(".previous.", "."))
        shutil.copytree(source / "recovery", root / "recovery")
        host(root, "--lab-restore", str(source.resolve(strict=True)))
    else:
        host(root, "--lab-init")
    issue_tls(root)
    distribute_pin(root)


def issue_tls(root):
    openssl = shutil.which("openssl")
    if not openssl:
        raise SystemExit("OpenSSL with req -addext is required")
    subprocess.run([openssl, "req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256",
                    "-days", "7", "-subj", "/CN=MAIN Synthetic", "-addext", "subjectAltName=IP:127.0.0.1",
                    "-addext", "extendedKeyUsage=serverAuth", "-addext", "basicConstraints=critical,CA:FALSE",
                    "-keyout", "server.key", "-out", "server.pem"], check=True, cwd=root / "host",
                   stderr=subprocess.DEVNULL, timeout=12)
    public = ssl.PEM_cert_to_DER_cert((root / "host/server.pem").read_text())
    (root / "host/server.der").write_bytes(public)


def distribute_pin(root):
    public = (root / "host/server.der").read_bytes()
    for name in ("A", "B"):
        (root / "devices" / name / "server.der").write_bytes(public)


@contextlib.contextmanager
def running(root, lose_ack=False):
    with Gateway(root, SERVER) as server:
        server.drop_next_ack = lose_ack
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        thread.start()
        try:
            yield server.server_port
        finally:
            server.shutdown()
            thread.join()


def http_checks(root, port):
    context = ssl.create_default_context(cafile=str(root / "host/server.pem"))
    for route, status, body in [("/v1/admin", 404, b"{}"), ("/v1/device", 413, b"x" * 370000),
                                ("/v1/device", 200, b"{}")]:
        conn = http.client.HTTPSConnection("127.0.0.1", port, context=context, timeout=6)
        conn.connect()
        assert conn.sock.version() == "TLSv1.3"
        conn.request("POST", route, body=None if status == 413 else body,
                     headers={"Content-Type": "application/json", "Content-Length": str(len(body))})
        reply = conn.getresponse()
        data = reply.read()
        assert reply.status == status and reply.getheader("Cache-Control") == "no-store"
        if status == 200:
            assert b'"invalid"' in data
        conn.close()
    context.maximum_version = ssl.TLSVersion.TLSv1_2
    try:
        http.client.HTTPSConnection("127.0.0.1", port, context=context, timeout=6).connect()
    except ssl.SSLError:
        print("PASS TLS 1.3 · TLS 1.2 rejected · routes, size, malformed JSON, no-store", flush=True)
    else:
        raise AssertionError("TLS downgrade")


def smoke(root, phase):
    subprocess.run([APP, "--smoke-m3", phase, root.name], cwd=PROJECT, check=True, timeout=60)


def check():
    if not __debug__:
        raise SystemExit("Run without -O")
    with tempfile.TemporaryDirectory(prefix="lab-m3-", dir=BUILD) as first, \
            tempfile.TemporaryDirectory(prefix="lab-m3-", dir=BUILD) as second:
        root, restored = Path(first), Path(second)
        provision(root)
        issue_tls(root)
        with running(root) as port:
            http_checks(root, port)
            smoke(root, "stale-pin")
            distribute_pin(root)
            smoke(root, "online")
        smoke(root, "offline")
        with running(root, lose_ack=True):
            smoke(root, "reconnect")
            host(root, "--lab-revoke", "B")
            smoke(root, "revoked")
            host(root, "--lab-rotate", "B")
            smoke(root, "rotated")
            host(root, "--lab-backup")
        with tempfile.TemporaryDirectory(prefix="lab-m3-", dir=BUILD) as prior:
            provision(Path(prior), source=root, previous=True)
            with running(Path(prior)):
                smoke(Path(prior), "previous")
        provision(restored, source=root)
        with running(restored):
            smoke(restored, "restored")
            smoke(restored, "burst")
        for directory in (root, restored):
            for file in directory.rglob("*"):
                if not file.is_file():
                    continue
                assert file.stat().st_mode & 0o077 == 0
                assert b"MAIN_M3_PRIVATE" not in file.read_bytes()
        print("PASS protected files · clean restore with new keys · temporary lab")


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=[
        "init", "serve", "A", "B", "revoke", "rotate", "renew-tls", "backup", "drill", "drill-previous", "check"])
    parser.add_argument("device", choices=["A", "B"], nargs="?")
    args = parser.parse_args()
    if (args.command in ("revoke", "rotate")) != bool(args.device):
        parser.error("use revoke or rotate followed by A or B")
    if args.command == "check":
        return check()
    if args.command == "init":
        LAB.mkdir(mode=0o700, exist_ok=False)
        provision(LAB)
        print("Стенд создан. Срок действия сертификата и устройств — 7 дней.")
    elif args.command == "renew-tls":
        issue_tls(LAB)
        distribute_pin(LAB)
        print("Сертификат и привязки стенда заменены.")
    elif args.command == "serve":
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
        port = int((LAB / "port").read_text()) if (LAB / "port").exists() else 0
        if port and not 1024 <= port <= 65535:
            raise SystemExit("Некорректный порт")
        with Gateway(LAB, SERVER, port=port) as server:
            print(f"MAIN · HTTPS 127.0.0.1:{server.server_port} · синтетический профиль", flush=True)
            try:
                server.serve_forever()
            except KeyboardInterrupt:
                pass
    elif args.command in ("A", "B"):
        os.execv(APP, [str(APP), "--server-lab", args.command])
    elif args.command in ("revoke", "rotate"):
        host(LAB, "--lab-" + args.command, args.device)
    elif args.command == "backup":
        host(LAB, "--lab-backup")
        print("Копия сохранена и прочитана.")
    else:
        with tempfile.TemporaryDirectory(prefix="lab-m3-", dir=BUILD) as folder:
            provision(Path(folder), source=LAB, previous=args.command == "drill-previous")
            print("Учебное восстановление выполнено в отдельной временной базе.")


if __name__ == "__main__":
    main()
