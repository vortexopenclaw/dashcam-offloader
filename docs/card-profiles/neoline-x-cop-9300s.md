# Neoline X-COP 9300s

Native profile ID: `neoline-9300s` (stable public ID). Official name: NEOLINE X-COP 9300s, a single front-camera radar/dash cam hybrid ([product page](https://neoline.com/product-neoline-x-cop-9300s/)).

## Evidence

One completed owner card scan (2026-12-17, Vortex Radar test unit):

- Root folders `Driving`, `Event`, `Parking`. Neoline documents automatic card allocation between these three folders.
- `Driving` held two short power-on clips named `INF_YYYYMMDD_HHMMSS.MP4`, 1920x1080, 30 playback FPS, H.264, 16.78-16.97 Mbps video track.
- `Event` and `Parking` were empty; parking mode was off. Their filename grammar is not yet observed.
- Two 4 KB MP4-named entries had no readable video metadata and are not recordings.
- Four root support files were read by the scanner but retained no model or firmware observation.

## Identity boundary

The profile is `manual_only`. The folder set and `INF_` filenames are not a model marker and are likely shared by other Neoline X-COP hybrids, so the scanner reports a Neoline layout hint and keeps generic import until the user selects this model. Exact automatic identification requires a model-bearing support-file observation.
