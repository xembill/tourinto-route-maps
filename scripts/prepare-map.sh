#!/usr/bin/env bash
# Prepares one road map for OSRM: downloads it from Geofabrik, builds the car network, asks it a question and packs it
# together with the program that reads it.
#
# Usage: prepare-map.sh <engine-build> <source> <destination>
# <source> is the file's path at Geofabrik without its ending, such as europe/greece/greece.
# Leaves <destination>/route-map.tar.zst and <destination>/route-map.sha256.
set -euo pipefail

fail() { printf 'route_map.prepare.%s\n' "$1" >&2; exit 1; }

build="${1:-}"
source="${2:-}"
destination="${3:-}"
[[ -x "${build}/osrm/bin/osrm-extract" && -n "${destination}" ]] || fail invalid_input
[[ "${source}" =~ ^[a-z0-9-]+(/[a-z0-9-]+){0,4}$ ]] || fail invalid_source
mkdir -p "${destination}"
work="$(mktemp -d)"
routed=''
cleanup() {
    [[ -z "${routed}" ]] || kill "${routed}" 2>/dev/null || true
    rm -rf -- "${work}"
}
trap cleanup EXIT
export LD_LIBRARY_PATH="${build}/osrm/lib"
osrm="${build}/osrm/bin"
package="${work}/package"
mkdir -p "${package}/map" "${package}/bin" "${package}/lib"

url="https://download.geofabrik.de/${source}-latest.osm.pbf"
# Geofabrik now and then refuses a connection for a moment; the next tries come after a while.
download() { curl --fail --silent --show-error --location --proto '=https' --retry 6 --retry-all-errors --retry-delay 30 --connect-timeout 20 --max-time "$1" --output "$2" "$3"; }
download 3600 "${work}/map.osm.pbf" "${url}" || fail download_failed
download 60 "${work}/map.md5" "${url}.md5" || fail download_failed
[[ "$(md5sum "${work}/map.osm.pbf" | cut -d ' ' -f 1)" == "$(cut -d ' ' -f 1 "${work}/map.md5")" ]] || fail download_corrupt

# The largest towns, by the population the map gives them; the question is asked between them.
osmium tags-filter --no-progress --omit-referenced --output "${work}/towns.osm.pbf" "${work}/map.osm.pbf" n/place=city,town
osmium export --no-progress --geometry-types=point --output-format=geojsonseq --format-option=print_record_separator=false --output - "${work}/towns.osm.pbf" \
    | jq -rs '[.[] | {at: .geometry.coordinates, people: ((.properties.population // "0") | gsub("[^0-9]"; "") | if . == "" then 0 else tonumber end)}]
        | sort_by(-.people) | .[:12] | map("\(.at[0]),\(.at[1])") | .[]' > "${work}/towns"
[[ "$(wc -l < "${work}/towns")" -ge 2 ]] || fail no_towns

mv "${work}/map.osm.pbf" "${package}/map/map.osm.pbf"
(
    cd "${package}/map"
    "${osrm}/osrm-extract" -p "${build}/osrm/profiles/car.lua" map.osm.pbf >/dev/null
    rm map.osm.pbf
    "${osrm}/osrm-partition" map.osrm >/dev/null
    "${osrm}/osrm-customize" map.osrm >/dev/null
)

# The prepared map must answer between towns that lie near its roads before it leaves CI; the server asks the same again.
"${osrm}/osrm-routed" --algorithm mld --mmap --ip 127.0.0.1 --port 5056 --max-table-size 1000 "${package}/map/map.osrm" >/dev/null 2>&1 &
routed=$!
towns="$(paste -sd ';' "${work}/towns")"
for _ in $(seq 1 120); do
    if curl --fail --silent --max-time 10 --output "${work}/answer.json" "http://127.0.0.1:5056/table/v1/driving/${towns}?annotations=duration"; then break; fi
    sleep 1
done
# The largest town with a road nearby and up to two others it can be driven to.
jq -r '[.sources[].distance <= 2000] as $near | .durations as $d
    | [range(0; $near | length) as $from | select($near[$from])
        | [$from, (range(0; $near | length) | select(. != $from and $near[.] and $d[$from][.] != null and $d[.][$from] != null and $d[$from][.] > 300))][:3]
        | select(length >= 2)][0] // [] | .[]' "${work}/answer.json" 2>/dev/null > "${work}/chosen" || fail not_answering
[[ -s "${work}/chosen" ]] || fail not_answering
while read -r index; do sed -n "$((index + 1))p" "${work}/towns"; done < "${work}/chosen" | paste -sd ';' - > "${package}/probe"
curl --fail --silent --max-time 10 "http://127.0.0.1:5056/table/v1/driving/$(< "${package}/probe")?annotations=duration" \
    | jq -e '.code == "Ok" and ([.durations[][] | select(. == null)] | length == 0)' >/dev/null || fail not_answering
kill "${routed}"
routed=''

cp -a "${osrm}/osrm-routed" "${package}/bin/"
cp -a "${build}/osrm/lib/." "${package}/lib/"
cp "${build}/VERSIONS" "${package}/VERSIONS"
printf 'source=%s\nprepared=%s\n' "${source}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "${package}/VERSIONS"
du -sm "${package}/map" | cut -f 1 | sed 's/^/map_megabytes=/' | tee -a "${package}/VERSIONS"
tar --zstd -C "${package}" -cf "${destination}/route-map.tar.zst" .
sha256sum "${destination}/route-map.tar.zst" | cut -d ' ' -f 1 > "${destination}/route-map.sha256"
