#!/usr/bin/env sh
# Install and verify native Termux dependencies without pip wheels or root.
set -eu

usage() {
    cat <<'EOF'
Usage: sh setup.sh [--repair] [--upgrade] [--raw] [--storage] [--venv] [--start]
       sh setup.sh --check [--raw]

Default: install required Termux packages; retry once with targeted repair if
OpenCV verification fails. Safe to run again.
  --repair   Reinstall D-Bus, Qt6 and OpenCV packages before verification.
  --upgrade  Also upgrade installed Termux packages (explicit opt-in).
  --raw      Install LibRaw/build tools and compile the native RAW decoder.
  --storage  Request Android shared-storage access.
  --venv     Create .venv with access to native Termux Python packages.
  --start    Start HDRer Studio after setup succeeds.
  --check    Verify only; no package installation or build.
  --help     Show this help.
EOF
}

repair=0
upgrade=0
raw=0
storage=0
start=0
check=0
venv=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --repair) repair=1 ;;
        --upgrade) upgrade=1 ;;
        --raw) raw=1 ;;
        --storage) storage=1 ;;
        --start) start=1 ;;
        --venv) venv=1 ;;
        --check) check=1 ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done
if [ "$check" -eq 1 ] && [ "$((repair+upgrade+storage+start+venv))" -ne 0 ]; then
    echo "--check cannot be combined with installation or start options." >&2
    exit 2
fi

cd "$(dirname "$0")"
if [ ! -f webui.py ] || [ ! -f studio_worker.py ]; then
    echo "Run this script from the HDRer repository." >&2
    exit 1
fi
if [ -z "${PREFIX:-}" ] || [ ! -x "$PREFIX/bin/pkg" ] || [ ! -x "$PREFIX/bin/apt-get" ]; then
    echo "Native Termux with the apt package manager is required." >&2
    exit 1
fi
if [ "$(id -u)" -eq 0 ]; then
    echo "Run in the normal Termux session, not as root." >&2
    exit 1
fi

SYSTEM_PY="$PREFIX/bin/python"
PY="$SYSTEM_PY"
APT="$PREFIX/bin/apt-get"
# Keep dependencies in Termux's package manager. Never pip-install desktop
# wheels, write library symlinks by hand, or change global linker settings.
export PATH="$PREFIX/bin:$PATH"
# Set only for this process and its children, before the native loader starts.
export LD_LIBRARY_PATH="$PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

select_python() {
    PY="$SYSTEM_PY"
    if [ -e .venv ] || [ -L .venv ]; then
        if [ ! -x .venv/bin/python ] || ! grep -Eiq '^include-system-site-packages[[:space:]]*=[[:space:]]*true[[:space:]]*
    [ -x "$PY" ] || { echo "Termux Python is missing." >&2; return 1; }
    [ -r "$PREFIX/lib/libdbus-1.so" ] || {
        echo "Required D-Bus library missing: $PREFIX/lib/libdbus-1.so" >&2
        return 1
    }
    "$PY" - <<'PY'
import sys
try:
    import cv2 as cv
    import numpy as np
except ImportError as exc:
    print("Native Python dependency import failed:", exc, file=sys.stderr)
    raise SystemExit(1)
print("Python:", sys.version.split()[0], flush=True)
print("Interpreter:", sys.executable, flush=True)
print("NumPy:", np.__version__, flush=True)
print("OpenCV:", cv.__version__, flush=True)
try:
    import studio_worker
    import webui
except Exception as exc:
    import traceback
    traceback.print_exc()
    print("HDRer module import failed; reinstalling system libraries may not help.", file=sys.stderr)
    raise SystemExit(3)
required = ("SIFT_create", "findHomography", "BFMatcher", "warpPerspective")
missing = [name for name in required if not hasattr(cv, name)]
if missing:
    print("OpenCV build lacks core features: " + ", ".join(missing), file=sys.stderr)
    raise SystemExit(3)
optional = ("phaseCorrelate", "findTransformECC", "calcOpticalFlowFarneback", "PyRotationWarper")
for name in optional:
    if not hasattr(cv, name):
        print("WARNING: OpenCV lacks " + name + "; related advanced processing may be unavailable.", flush=True)
img = np.full((16, 16, 3), 100, np.uint8)
for ext, value in ((".jpg", img), (".png", img.astype(np.uint16)*257)):
    try:
        ok, encoded = cv.imencode(ext, value)
        decoded = cv.imdecode(encoded, cv.IMREAD_UNCHANGED) if ok else None
        if decoded is None:
            raise ValueError("codec round-trip failed")
    except Exception as exc:
        print("Required image codec failed: " + ext + ": " + str(exc), file=sys.stderr)
        raise SystemExit(3)
try:
    import tempfile
    from pathlib import Path
    import rgbe
    with tempfile.TemporaryDirectory() as tmp:
        path=Path(tmp)/"probe.hdr"
        linear=img.astype(np.float32)/10
        rgbe.write(path,linear)
        np.testing.assert_allclose(rgbe.read(path),linear,rtol=.01)
except Exception as exc:
    print("Native HDR codec check failed:", exc, file=sys.stderr)
    raise SystemExit(3)
print("HDRer core imports, SDR codecs and native Radiance HDR: OK", flush=True)
PY
}

diagnose() {
    echo "Dependency diagnostics:" >&2
    echo "LD_LIBRARY_PATH=$LD_LIBRARY_PATH" >&2
    "$PREFIX/bin/apt-cache" policy dbus qt6-qtbase opencv opencv-python python python-numpy >&2 || :
    "$PREFIX/bin/dpkg" --audit >&2 || :
    ls -l "$PREFIX"/lib/libdbus-1.so* "$PREFIX"/lib/libQt6DBus.so* >&2 || :
    "$PREFIX/bin/dpkg" -L dbus 2>/dev/null | grep libdbus >&2 || :
    if [ -x "$PY" ]; then
        "$PY" -c 'import cv2; print(cv2.__version__)' >&2 || :
    fi
}

repair_packages() {
    echo "Repairing D-Bus, Qt6 and OpenCV packages..."
    "$APT" --no-remove -y --fix-broken install
    "$APT" --no-remove -y install --reinstall dbus qt6-qtbase opencv opencv-python python-numpy
}

check_raw() {
    [ -x native/hdrer-raw-decode ] || {
        echo "RAW decoder missing. Run sh setup.sh --raw." >&2
        return 1
    }
    # The native tool must load and exit with its documented usage error
    # when called without arguments; a loader failure is not success.
    code=0
    native/hdrer-raw-decode >/dev/null 2>&1 || code=$?
    if [ "$code" -ne 2 ]; then
        echo "RAW decoder failed its usage check (exit $code)." >&2
        return 1
    fi
    echo "Native RAW decoder: OK"
}

if [ "$check" -eq 1 ]; then
    select_python
    if probe; then :; else
        probe_code=$?
        if [ "$probe_code" -ne 3 ]; then diagnose; fi
        exit 1
    fi
    if [ "$raw" -eq 1 ]; then check_raw; fi
    exit 0
fi

echo "Setting up HDRer for native Termux..."
"$APT" update
"$APT" --no-remove -y install x11-repo
"$APT" update
if [ "$upgrade" -eq 1 ]; then
    "$APT" --no-remove -y upgrade
fi
"$APT" --no-remove -y install git python python-numpy opencv-python exiftool dbus
if [ "$repair" -eq 1 ]; then repair_packages; fi
if [ "$venv" -eq 1 ] && [ ! -e .venv ] && [ ! -L .venv ]; then
    # No pip bootstrapping required: all current dependencies are native packages.
    "$SYSTEM_PY" -m venv --system-site-packages --without-pip .venv
fi
select_python
if probe; then
    :
else
    probe_code=$?
    if [ "$probe_code" -eq 3 ]; then
        echo "Setup stopped because a core feature or application check failed, not because a shared library is missing." >&2
        echo "See the specific error above. Package repair is not automatically repeated." >&2
        exit 1
    fi
    if [ "$repair" -eq 0 ]; then repair_packages; fi
    if ! probe; then
        diagnose
        echo "Setup failed. See the specific probe error above." >&2
        exit 1
    fi
fi
if [ "$raw" -eq 1 ]; then
    "$APT" --no-remove -y install clang pkg-config libraw
    sh native/build.sh
    check_raw
fi
if [ "$storage" -eq 1 ]; then
    "$PREFIX/bin/termux-setup-storage"
fi

echo "HDRer setup complete."
echo "Start: sh start.sh"
if [ "$start" -eq 1 ]; then
    exec sh start.sh
fi
 .venv/pyvenv.cfg; then
            echo "Existing .venv is incomplete or isolated from Termux packages." >&2
            echo "Rename it and run sh setup.sh --venv to create a compatible environment." >&2
            return 1
        fi
        PY="$PWD/.venv/bin/python"
    fi
}

probe() {
    [ -x "$PY" ] || { echo "Termux Python is missing." >&2; return 1; }
    [ -r "$PREFIX/lib/libdbus-1.so" ] || {
        echo "Required D-Bus library missing: $PREFIX/lib/libdbus-1.so" >&2
        return 1
    }
    "$PY" - <<'PY'
import sys
try:
    import cv2 as cv
    import numpy as np
except ImportError as exc:
    print("Native Python dependency import failed:", exc, file=sys.stderr)
    raise SystemExit(1)
print("Python:", sys.version.split()[0], flush=True)
print("NumPy:", np.__version__, flush=True)
print("OpenCV:", cv.__version__, flush=True)
try:
    import studio_worker
    import webui
except Exception as exc:
    import traceback
    traceback.print_exc()
    print("HDRer module import failed; reinstalling system libraries may not help.", file=sys.stderr)
    raise SystemExit(3)
required = ("SIFT_create", "findHomography", "BFMatcher", "warpPerspective")
missing = [name for name in required if not hasattr(cv, name)]
if missing:
    print("OpenCV build lacks core features: " + ", ".join(missing), file=sys.stderr)
    raise SystemExit(3)
optional = ("phaseCorrelate", "findTransformECC", "calcOpticalFlowFarneback", "PyRotationWarper")
for name in optional:
    if not hasattr(cv, name):
        print("WARNING: OpenCV lacks " + name + "; related advanced processing may be unavailable.", flush=True)
img = np.full((16, 16, 3), 100, np.uint8)
for ext, value in ((".jpg", img), (".png", img.astype(np.uint16)*257)):
    try:
        ok, encoded = cv.imencode(ext, value)
        decoded = cv.imdecode(encoded, cv.IMREAD_UNCHANGED) if ok else None
        if decoded is None:
            raise ValueError("codec round-trip failed")
    except Exception as exc:
        print("Required image codec failed: " + ext + ": " + str(exc), file=sys.stderr)
        raise SystemExit(3)
try:
    import tempfile
    from pathlib import Path
    import rgbe
    with tempfile.TemporaryDirectory() as tmp:
        path=Path(tmp)/"probe.hdr"
        linear=img.astype(np.float32)/10
        rgbe.write(path,linear)
        np.testing.assert_allclose(rgbe.read(path),linear,rtol=.01)
except Exception as exc:
    print("Native HDR codec check failed:", exc, file=sys.stderr)
    raise SystemExit(3)
print("HDRer core imports, SDR codecs and native Radiance HDR: OK", flush=True)
PY
}

diagnose() {
    echo "Dependency diagnostics:" >&2
    echo "LD_LIBRARY_PATH=$LD_LIBRARY_PATH" >&2
    "$PREFIX/bin/apt-cache" policy dbus qt6-qtbase opencv opencv-python python python-numpy >&2 || :
    "$PREFIX/bin/dpkg" --audit >&2 || :
    ls -l "$PREFIX"/lib/libdbus-1.so* "$PREFIX"/lib/libQt6DBus.so* >&2 || :
    "$PREFIX/bin/dpkg" -L dbus 2>/dev/null | grep libdbus >&2 || :
    if [ -x "$PY" ]; then
        "$PY" -c 'import cv2; print(cv2.__version__)' >&2 || :
    fi
}

repair_packages() {
    echo "Repairing D-Bus, Qt6 and OpenCV packages..."
    "$APT" --no-remove -y --fix-broken install
    "$APT" --no-remove -y install --reinstall dbus qt6-qtbase opencv opencv-python python-numpy
}

check_raw() {
    [ -x native/hdrer-raw-decode ] || {
        echo "RAW decoder missing. Run sh setup.sh --raw." >&2
        return 1
    }
    # The native tool must load and exit with its documented usage error
    # when called without arguments; a loader failure is not success.
    code=0
    native/hdrer-raw-decode >/dev/null 2>&1 || code=$?
    if [ "$code" -ne 2 ]; then
        echo "RAW decoder failed its usage check (exit $code)." >&2
        return 1
    fi
    echo "Native RAW decoder: OK"
}

if [ "$check" -eq 1 ]; then
    if probe; then :; else
        probe_code=$?
        if [ "$probe_code" -ne 3 ]; then diagnose; fi
        exit 1
    fi
    if [ "$raw" -eq 1 ]; then check_raw; fi
    exit 0
fi

echo "Setting up HDRer for native Termux..."
"$APT" update
"$APT" --no-remove -y install x11-repo
"$APT" update
if [ "$upgrade" -eq 1 ]; then
    "$APT" --no-remove -y upgrade
fi
"$APT" --no-remove -y install git python python-numpy opencv-python exiftool dbus
if [ "$repair" -eq 1 ]; then repair_packages; fi
if probe; then
    :
else
    probe_code=$?
    if [ "$probe_code" -eq 3 ]; then
        echo "Setup stopped because a core feature or application check failed, not because a shared library is missing." >&2
        echo "See the specific error above. Package repair is not automatically repeated." >&2
        exit 1
    fi
    if [ "$repair" -eq 0 ]; then repair_packages; fi
    if ! probe; then
        diagnose
        echo "Setup failed. See the specific probe error above." >&2
        exit 1
    fi
fi
if [ "$raw" -eq 1 ]; then
    "$APT" --no-remove -y install clang pkg-config libraw
    sh native/build.sh
    check_raw
fi
if [ "$storage" -eq 1 ]; then
    "$PREFIX/bin/termux-setup-storage"
fi

echo "HDRer setup complete."
echo "Start: sh start.sh"
if [ "$start" -eq 1 ]; then
    exec sh start.sh
fi
