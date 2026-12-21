# Runner Horizon

A Connect IQ watch face for the **Garmin fēnix 9 Pro 47mm** (454×454 AMOLED,
device id `fenix9pro47mm`, Connect IQ API 6.0.3).

The face is a small landscape: sky above, ground below. A mauve sun (with halo)
travels its arc from sunrise to sunset; at night it becomes a crescent moon
travelling from sunset to the next sunrise. The ground holds recovery metrics
and this week's running progress against a per-day plan.

![Runner Horizon V6.8 — day, rain, night, AOD, goal exceeded (simulator)](screenshots/preview-v68.png)

## Features (V6.8)

- **Sky / ground layout** split at the horizon, with sunrise/sunset labels and
  the sun/moon position computed from real sunrise/sunset times
  (`Toybox.Weather`, NOAA fallback).
- **Catppuccin themes**: Latte by day, Frappé by night, switching automatically
  at sunrise/sunset. Mauve is reserved for the sun/moon and weekly progress.
- **Weather on the sun path**: hourly precipitation-chance dots replace the
  dotted future path (bigger dot = higher chance), plus a caption between the
  sunrise/sunset labels — temperature with a smart suffix
  (`RAIN 15h` → dew point `DP` → `FEEL` → daily `H/L`). Stale data (>3 h) is
  hidden automatically.
- **Recovery row** with monochrome icons: heart rate, Body Battery (icon fills
  to the actual %), recovery time, sleep score. Missing data shows `--`.
- **Weekly running plan**: set km per day (`weeklyPlanKm`); the bottom arc
  shows progress, a short notch marks where the plan says you should be right
  now, and a `PLAN −3.4` / `PLAN +1.2` line under the weekly total shows km
  behind/ahead of plan (12h and 24h clocks both use the real time). Weekly distance
  comes from the `WEEKLY_RUN_DISTANCE` complication (running only, no walking).
- **AOD (always-on)**: black background, time (same vector face as the awake
  time), shortened horizon and the sun/moon only, shifted a few pixels each
  minute against burn-in.
- Vector fonts cached once in `onLayout`; layout scales with screen size
  (`s = width / 454`).

## Settings

Change in the Garmin Connect IQ phone app (face → Settings) or on the watch
(hold Menu → Watch Face → Customize):

| Setting | Values | Default |
|---|---|---|
| Theme | Auto Solar / Frappé dark / Latte light | Auto Solar |
| Day theme | Latte (light day) / Frappé (dark all day) | Latte |
| Weekly plan km | 7 comma-separated numbers, starting from your first day of week | `0,10,8,10,0,8,12` |
| Weekly goal (km) | 0–300, fallback when the plan string is empty/invalid | 48 |

## Build

Requirements: Connect IQ SDK 9.x with the `fenix9pro47mm` device files, and
your own developer key (never commit it — `.gitignore` blocks `developer_key*`).

```bash
# Create a developer key once, back it up: store updates must use the same key
openssl genrsa -out developer_key.pem 4096
openssl pkcs8 -topk8 -inform PEM -outform DER -in developer_key.pem -out developer_key.der -nocrypt

# Build .prg for sideloading
mkdir -p bin
monkeyc -f monkey.jungle -d fenix9pro47mm -o bin/RunnerHorizon.prg -y developer_key.der -w

# Export .iq for the Connect IQ Store
monkeyc -e -f monkey.jungle -o bin/RunnerHorizon.iq -y developer_key.der -w
```

Sideload: copy the `.prg` into `GARMIN/APPS/` on the watch (on macOS the watch
is MTP — use OpenMTP, and quit Garmin Express first). Delete old `.prg` files
with the same app id, otherwise the watch may load a stale build.

Publish: upload the `.iq` in the
[developer dashboard](https://apps.garmin.com/developer/dashboard) — beta app
first (separate app id, no review, only your account), then public
(Garmin review within ~72 hours). The face collects and sends no data; it only
reads on-device metrics (`ComplicationSubscriber`, `SensorHistory` permissions).

## Project layout

```
manifest.xml                  # app id, device fenix9pro47mm, permissions
monkey.jungle                 # source/resource paths
source/KhanhWatchFaceApp.mc   # entry point
source/KhanhWatchFaceView.mc  # all drawing (sky, sun path, ground, AOD)
resources/strings/            # app name + setting labels
resources/properties/         # setting defaults
resources/settings/           # setting definitions
resources/drawables/          # launcher icon
screenshots/                  # preview renders
```

`DEBUG_CASE` at the top of `KhanhWatchFaceView.mc` (default `-1` = off) can
override time/data for layout testing: sunrise edge, noon, near-sunset rain,
early/late night, AOD, no weather, missing HR, over-goal week, dark day theme.
