#!/usr/bin/env python3
"""C1: the identity of the build a tap-matrix run tested. Reads DerivedData's products and writes
{"builtFrom", "tree", "app", "widgets", "testBundle"}: the commit and tree run.sh recorded at build
time (tapmatrix-built-from.json) and the SHA-256 of the app's, the widget extension's and the
XCUITest bundle's code. A missing part is null, and the record then fails.
In a Debug build an executable is only a small starter and the code is in <name>.debug.dylib beside it: then the digest is over
both, and a starter without its dylib is null."""
import argparse, hashlib, json, os


def sha256(path):
    if not path or not os.path.isfile(path):
        return None
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def code(path):
    """One digest for a program: its executable, with its .debug.dylib when it is only the starter of one."""
    own = sha256(path)
    if own is None:
        return None
    dylib = path + ".debug.dylib"
    with open(path, "rb") as f:
        starter = os.path.basename(dylib).encode() in f.read()
    if not starter and not os.path.exists(dylib):
        return own
    real = sha256(dylib)
    return real and hashlib.sha256(f"{own} {real}".encode()).hexdigest()


def find(root, rel_dir, name):
    for base, dirs, files in os.walk(root):
        if base.endswith(rel_dir) and name in files:
            return os.path.join(base, name)
    return None


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--dd", required=True); ap.add_argument("--out", required=True)
    a = ap.parse_args()
    products = os.path.join(a.dd, "Build", "Products", "Debug-iphonesimulator")
    built = {}
    try:
        built = json.load(open(os.path.join(a.dd, "tapmatrix-built-from.json")))
    except (OSError, ValueError):
        pass
    out = {"builtFrom": built.get("sha"), "tree": built.get("tree"),
           "app": code(os.path.join(products, "Hearth.app", "Hearth")),
           "widgets": code(os.path.join(products, "Hearth.app", "PlugIns", "HearthWidgets.appex", "HearthWidgets")),
           "testBundle": code(find(products, "HearthTapMatrixTests.xctest", "HearthTapMatrixTests"))}
    json.dump(out, open(a.out, "w"), indent=1, sort_keys=True)
    print("build identity:", {k: (v[:12] if isinstance(v, str) else v) for k, v in out.items()})


if __name__ == "__main__":
    main()
