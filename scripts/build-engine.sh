#!/usr/bin/env bash
# Builds OSRM for Ubuntu 24.04 from pinned upstream versions: osrm-routed, the preparation tools and the car profile.
#
# Usage: build-engine.sh <destination>
set -euo pipefail

OSRM_TAG='v26.10.0'
# OSRM resolves its libraries with vcpkg since v26; the same vcpkg commit as its own baseline (vcpkg-configuration.json).
VCPKG_COMMIT='d015e31e90838a4c9dfa3eed45979bc70d9357fc'

destination="${1:-}"
[[ -n "${destination}" && ! -e "${destination}" ]] || { printf 'route_engine.build.invalid_destination\n' >&2; exit 1; }
work="$(mktemp -d)"
trap 'rm -rf -- "${work}"' EXIT

sudo apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    build-essential git pkg-config ca-certificates ninja-build autoconf automake libtool curl zip unzip tar \
    libasio-dev libssl-dev >/dev/null
# OSRM needs CMake 3.29 or newer, newer than Ubuntu's; the GitHub runner brings its own in /usr/local/bin.
cmake --version | head -1

# vcpkg builds every OSRM library from source as static libraries, so osrm-routed needs only the system C++ runtime.
git clone --quiet https://github.com/microsoft/vcpkg.git "${work}/vcpkg"
git -C "${work}/vcpkg" -c advice.detachedHead=false checkout --quiet "${VCPKG_COMMIT}"
"${work}/vcpkg/bootstrap-vcpkg.sh" -disableMetrics >/dev/null
export VCPKG_ROOT="${work}/vcpkg"

git clone --quiet --depth 1 --branch "${OSRM_TAG}" https://github.com/Project-OSRM/osrm-backend.git "${work}/osrm"
(
    cd "${work}/osrm"
    cmake --preset ci-linux -DENABLE_LTO=OFF -DCMAKE_INSTALL_PREFIX="${work}/osrm-install" >/dev/null
    cmake --build --preset ci-linux >/dev/null
    cmake --install build >/dev/null
)
mkdir -p "${destination}"
install -d "${destination}/osrm/bin" "${destination}/osrm/lib" "${destination}/osrm/profiles"
for program in osrm-routed osrm-extract osrm-partition osrm-customize; do
    install -m 0755 "${work}/osrm-install/bin/${program}" "${destination}/osrm/bin/${program}"
done
if compgen -G "${work}/osrm-install/lib/*.so*" >/dev/null; then
    cp -a "${work}/osrm-install/lib/"*.so* "${destination}/osrm/lib/"
fi
cp -a "${work}/osrm/profiles/." "${destination}/osrm/profiles/"
printf 'osrm=%s\n' "${OSRM_TAG}" > "${destination}/VERSIONS"

# A program that cannot find a library would only fail on the server.
for program in "${destination}/osrm/bin/"*; do
    if [[ "$(LD_LIBRARY_PATH="${destination}/osrm/lib" ldd "${program}")" == *'not found'* ]]; then
        printf 'route_engine.build.missing_library %s\n' "$(basename "${program}")" >&2
        exit 1
    fi
done
