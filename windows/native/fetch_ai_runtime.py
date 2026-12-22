"""Puts what RawBoy Desktop's neural networks run on beside the app's other DLLs:

    python windows/native/fetch_ai_runtime.py x64 windows/native/build/x64

ONNX Runtime with DirectML, and DirectML itself (Windows' own is older), from NuGet; and the Visual C++ libraries that
Microsoft's build of ONNX Runtime needs, which a new Windows doesn't have, from the Visual Studio of this machine.
The version of ONNX Runtime is at least the api-… of windows/crates/rawboy-ai/Cargo.toml.
"""
import hashlib
import io
import pathlib
import re
import shutil
import subprocess
import sys
import time
import urllib.request
import zipfile

# Name, version, the package's SHA-256, the DLL in it.
PACKAGES = [
    ("microsoft.ml.onnxruntime.directml", "1.24.4", "57e9f11b73437bef7a309496135d4c1f96b1a8e9ddba60013fa27bfc1d788681",
     "runtimes/win-{arch}/native/onnxruntime.dll"),
    ("microsoft.ai.directml", "1.15.4", "4e7cb7ddce8cf837a7a75dc029209b520ca0101470fcdf275c1f49736a3615b9",
     "bin/{arch}-win/DirectML.dll"),
]


def download(url: str) -> bytes:
    for attempt in range(5):
        try:
            with urllib.request.urlopen(url, timeout=60) as answer:
                return answer.read()
        except OSError as e:
            print(f"{url}: {e}")
            if attempt == 4:
                raise
            time.sleep(10)
    raise AssertionError


def visual_cpp(arch: str) -> pathlib.Path:
    """The folder with the libraries an app may bring along."""
    vswhere = r"C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe"
    studio = subprocess.check_output([vswhere, "-latest", "-products", "*", "-property", "installationPath"], text=True).strip()
    found = sorted(pathlib.Path(studio, "VC/Redist/MSVC").glob(f"*/{arch}/Microsoft.VC*.CRT/msvcp140.dll"))
    if not found:
        sys.exit(f"No Visual C++ libraries for {arch} in {studio}")
    return found[-1].parent


def main(arch: str, out: pathlib.Path):
    out.mkdir(parents=True, exist_ok=True)
    for name, version, sha256, path in PACKAGES:
        package = download(f"https://api.nuget.org/v3-flatcontainer/{name}/{version}/{name}.{version}.nupkg")
        actual = hashlib.sha256(package).hexdigest()
        if actual != sha256:
            sys.exit(f"{name} {version} has SHA-256 {actual}, expected {sha256}")
        path = path.format(arch=arch)
        dll = out / pathlib.PurePosixPath(path).name
        dll.write_bytes(zipfile.ZipFile(io.BytesIO(package)).read(path))
        print(f"{dll} from {name} {version}")
    if sys.platform != "win32":
        print("Not on Windows: without the Visual C++ libraries")
        return
    # What a DLL needs is named in it, as plain text. The libraries need each other too, and ARM64 not all that x64 does.
    folder = visual_cpp(arch)
    needed = ["onnxruntime.dll"]
    for name in needed:
        if name != "onnxruntime.dll":
            shutil.copy(folder / name, out)
            print(f"{out / name} from {folder}")
        text = (out / name).read_bytes().lower()
        for other in re.findall(rb"\b(?:vcruntime|msvcp|concrt)140\w*\.dll", text):
            if other.decode() not in needed:
                needed.append(other.decode())


if __name__ == "__main__":
    main(sys.argv[1], pathlib.Path(sys.argv[2]))
