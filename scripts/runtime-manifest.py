#!/usr/bin/env python3
"""Writes the manifest of the .NET runtime that a DotPad app downloads on first start, instead of shipping it.

The app (app/lib/platform/runtime_installer.dart) downloads every archive listed, checks its SHA-256, and unpacks
the entries the archive's "map" names into its own .NET folder. Every file comes from Microsoft's official
downloads (builds.dotnet.microsoft.com, nuget.org); this script downloads each once to hash it.

  runtime-manifest.py desktop OUT --rid linux-x64 --runtime 11.0.1 --aspnetcore 11.0.1 [--cache DIR]
  runtime-manifest.py android OUT --arch arm64 --runtime 11.0.1 [--cache DIR]

Manifest:
  {"version": "<Microsoft.NETCore.App version>",
   "archives": [{"url", "sha256", "size", "format": "zip" | "tar.gz",
                 "map": {"<archive path prefix>": "<target path prefix>"},   # longest prefix wins
                 "exclude": ["<archive path>", ...]}]}
"""
import argparse
import hashlib
import json
import os
import shutil
import sys
import urllib.request
import zipfile

NUGET = "https://api.nuget.org/v3-flatcontainer"
DOTNET = "https://builds.dotnet.microsoft.com/dotnet"


def fetch(url, cache):
    os.makedirs(cache, exist_ok=True)
    path = os.path.join(cache, url.rsplit("/", 1)[1])
    if not os.path.exists(path):
        print(f"    downloading {url}", file=sys.stderr)
        tmp = path + ".part"
        with urllib.request.urlopen(url) as response, open(tmp, "wb") as out:
            shutil.copyfileobj(response, out, 1 << 20)
        os.replace(tmp, path)
    return path


def archive(url, cache, fmt, mapping, exclude=()):
    path = fetch(url, cache)
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return {
        "url": url,
        "sha256": digest.hexdigest(),
        "size": os.path.getsize(path),
        "format": fmt,
        "map": mapping,
        **({"exclude": sorted(exclude)} if exclude else {}),
    }


def nupkg(cache, package, version, mapping, keep=lambda name: True):
    pid = package.lower()
    url = f"{NUGET}/{pid}/{version}/{pid}.{version}.nupkg"
    path = fetch(url, cache)
    names = zipfile.ZipFile(path).namelist()
    exclude = [n for n in names if not n.endswith("/") and any(n.startswith(p) for p in mapping) and not keep(n)]
    return archive(url, cache, "zip", mapping, exclude)


def ref_pack(cache, version):
    return nupkg(cache, "Microsoft.NETCore.App.Ref", version,
                 {"ref/": f"packs/Microsoft.NETCore.App.Ref/{version}/ref/"})


def desktop(args):
    windows = args.rid.startswith("win-")
    ext = "zip" if windows else "tar.gz"
    v = args.aspnetcore
    return [
        # dotnet host, Microsoft.NETCore.App and Microsoft.AspNetCore.App: everything DotPad.Server runs on.
        archive(f"{DOTNET}/aspnetcore/Runtime/{v}/aspnetcore-runtime-{v}-{args.rid}.{ext}", args.cache, ext, {"": ""}),
        # Reference assemblies (with their documentation) that user programs compile against.
        ref_pack(args.cache, args.runtime),
    ]


def android(args):
    v, arch = args.runtime, args.arch
    rt = f"runtimes/linux-bionic-{arch}/"
    framework = f"shared/Microsoft.NETCore.App/{v}/"
    skipped = ("libmscordaccore.so", "libmscordbi.so")  # debugger components

    def runtime_file(name):
        if not name.startswith(rt + "native/"):
            return True
        base = name.rsplit("/", 1)[1]
        return base.endswith(".so") and base not in skipped  # no static archives

    return [
        # CoreCLR and the base class library: Microsoft's build of .NET for Android's bionic libc.
        _bionic(args, rt, framework, runtime_file),
        # ASP.NET Core (managed only, so the linux build runs on bionic as well).
        _lib_pack(args.cache, f"Microsoft.AspNetCore.App.Runtime.linux-{arch}", v, f"runtimes/linux-{arch}/lib/",
                  f"shared/Microsoft.AspNetCore.App/{v}/"),
        ref_pack(args.cache, v),
    ]


def _tfm_dir(path, prefix):
    """The lib/net<x>.<y>/ folder inside a package."""
    names = zipfile.ZipFile(path).namelist()
    dirs = sorted({n[len(prefix):].split("/", 1)[0] for n in names if n.startswith(prefix) and n.count("/") > prefix.count("/")})
    if len(dirs) != 1:
        raise SystemExit(f"expected one target framework under {prefix}, found {dirs}")
    return f"{prefix}{dirs[0]}/"


def _pkg_url(package, version):
    pid = package.lower()
    return f"{NUGET}/{pid}/{version}/{pid}.{version}.nupkg"


def _bionic(args, rt, framework, keep):
    package = f"Microsoft.NETCore.App.Runtime.linux-bionic-{args.arch}"
    path = fetch(_pkg_url(package, args.runtime), args.cache)
    lib = _tfm_dir(path, rt + "lib/")
    return nupkg(args.cache, package, args.runtime, {
        lib: framework,
        rt + "native/": framework,
        rt + "native/libhostfxr.so": f"host/fxr/{args.runtime}/libhostfxr.so",
    }, keep)


def _lib_pack(cache, package, version, prefix, target):
    path = fetch(_pkg_url(package, version), cache)
    return nupkg(cache, package, version, {_tfm_dir(path, prefix): target})


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("target", choices=["desktop", "android"])
    parser.add_argument("out")
    parser.add_argument("--runtime", required=True, help="Microsoft.NETCore.App version")
    parser.add_argument("--aspnetcore", help="Microsoft.AspNetCore.App version (desktop; default: --runtime)")
    parser.add_argument("--rid", help="desktop runtime identifier, e.g. linux-x64, osx-arm64, win-x64")
    parser.add_argument("--arch", help="android architecture: arm64 or x64")
    parser.add_argument("--cache", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".dotnet", "downloads"))
    args = parser.parse_args()
    args.aspnetcore = args.aspnetcore or args.runtime
    if args.target == "desktop" and not args.rid:
        parser.error("desktop needs --rid")
    if args.target == "android" and args.arch not in ("arm64", "x64"):
        parser.error("android needs --arch arm64 or x64")

    archives = desktop(args) if args.target == "desktop" else android(args)
    manifest = {"version": args.runtime, "archives": archives}
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    with open(args.out, "w") as f:
        json.dump(manifest, f, indent=1)
    total = sum(a["size"] for a in archives)
    print(f"    {args.out}: {len(archives)} downloads, {total / 1048576:.0f} MB", file=sys.stderr)


if __name__ == "__main__":
    main()
