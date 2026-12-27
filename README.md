# Road maps

Prepares one country's road map for [OSRM](https://project-osrm.org) from
[Geofabrik](https://download.geofabrik.de)'s extracts and packs it with the program that reads it.

`Prepare map` is started by TourInto (`route-maps:sync` in the backend); it can also be run by hand from the Actions page.
No secrets, no server access: the app takes the package of the run it started and checks its digest.

Map data © OpenStreetMap contributors, ODbL.
