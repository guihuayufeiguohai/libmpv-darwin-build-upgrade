# patches/

Status of every patch in this directory after the mpv 0.41.0 upgrade.
"Referenced" means it is applied by a `nix/packages/mk-pkg-*/default.nix`.

## Applied

| file | target | status |
|---|---|---|
| `mpv-041-audiounit.patch` | mpv 0.41 | **new** — audio tap + iOS shared `AVAudioSession` refcounting (supersedes `ao_audiounit_tap.patch` + `mpv-audiounit-shared-session.patch`) |
| `mpv-041-bluray-http.patch` | mpv 0.41 | **new** — HTTP/HTTPS Blu-ray streaming, `stream_seek()` bool fix, `.iso`/`.img` autodetection plus a `bdmv-http` stream handler so `https://…/x.iso` reaches libbluray instead of being probed by libavformat (supersedes `stream_bluray.patch` + `bluray_autodetect_v036.patch`) |
| `ffmpeg-fix-vp9-hwaccel.patch` | FFmpeg 7.0.2 | unchanged, applies |
| `ffmpeg-fix-ios-hdr-texture.patch` | FFmpeg 7.0.2 | unchanged, applies |
| `ffmpeg-fix-dash-base-url-escape.patch` | FFmpeg 7.0.2 | unchanged, applies |
| `ltmain-target-passthrough.patch` | libass | unchanged |

All three applied FFmpeg patches are byte-identical to the copies the
`melodink` reference build applies to FFmpeg 7.0.2, so they are known-good.

## Deliberately not applied

| file | why |
|---|---|
| `ffmpeg-fix-hls-mp4-seek.patch` | written against FFmpeg 6.0; hunks no longer match `libavformat/hls.c` in 7.0.2. `melodink` disables it for the same reason. |
| `ipt_c2_p5.patch` | **obsolete.** It taught mpv 0.36 about Dolby Vision Profile 5 (IPT-PQ-C2) through `enum mp_csp`, which no longer exists. mpv 0.41 delegates colour handling to libplacebo and already ships `PL_COLOR_SYSTEM_DOLBYVISION`, so DOVI/IPTPQc2 is handled natively by `vo=gpu-next`. |
| `mpv-fix-missing-objc.patch` | **obsolete.** mpv 0.41 already calls `add_languages('objc', native: false)` for darwin, and our cross files set `host_machine.system = 'darwin'`. |
| `mpv-remove-libass.patch` | two of its targets (`sub/ass.h`, `sub/ass_types.h`) do not exist in 0.41, and `player/command.c` plus `meson.build` were heavily refactored. Needs a re-port if the libass-free `audio` variant is still required. Note 0.41 makes libass unconditional. |
| `ao_audiounit_tap.patch` | superseded by `mpv-041-audiounit.patch` |
| `mpv-audiounit-shared-session.patch` | superseded by `mpv-041-audiounit.patch` |
| `stream_bluray.patch` | superseded by `mpv-041-bluray-http.patch` |
| `bluray_autodetect_v036.patch` | superseded by `mpv-041-bluray-http.patch`; also structurally malformed on its own ("corrupt patch") |

The superseded and obsolete files are kept for reference only. They are not
referenced by any Nix expression and are not applied to anything.

## Vulkan / MoltenVK patches (stage 1 of route C, branch `vulkan-ios`)

The four `mpv-041-vulkan-000{1,2,4,5}-*.patch` files are copies of mpv_kit's
upstream patches against mpv 0.41.0. They add `MPV_RENDER_API_TYPE_VULKAN`,
the gpu-next Vulkan render backend, FFmpeg hwdec device extensions and a
`get_info` report. They are **not applied by `mk-pkg-mpv/default.nix` yet** —
see `C-ROUTE-IOS.md` stage 2. Verified locally: `0001 → 0002 → 0004 → 0005`
apply cleanly and in order on a pristine 0.41.0 tree that already has
`mpv-041-audiounit.patch` and `mpv-041-bluray-http.patch`.

`mpv-041-libmpv-renderer-selection.patch` (the OpenGL/gpu-next "route A"
patch used on `main`) **conflicts** with 0004 — both rewrite
`vo_gpu_next.c` and `vo_libmpv.c`. On the Vulkan branch, apply the four
Vulkan patches instead and leave the route A patch out.

`mpv-041-vulkan-0010-pgs-colorspace.patch` fixes PGS/VobSub dead-white on
HDR: gpu-next's `SUBBITMAP_BGRA` path inherited the video color space
(`ol->color = src->params.color`), so on PQ/DV the sRGB subtitle white was
read as PQ white. It adds `--image-subs-colorspace=video|sdr|auto` (default
`video`); the App sets `auto` so HDR keeps the bitmap in sRGB with an
independent white level via `--image-subs-hdr-peak`. Ref: mpv #18286.

`mpv-041-vulkan-0011-mkv-subtitle-preroll.patch` fixes the "PGS subtitle
missing after seeking into the middle of a line" problem. Bitmap subtitles
only carry the *show* command at the start of a line, and demux_mkv's preroll
window defaults to 1s (in `index` mode it is only used when the file carries
a duration index), so the current line's packet is skipped on seek and
nothing appears until the next line. The patch enables the preroll on every
seek and widens it to 10s — the value mpv already uses for the duration-index
path. Cost is demux-only: audio/video packets inside the preroll window are
dropped in the demuxer and never reach the decoders.

`mpv-041-vulkan-0007-subtitle-no-refresh-seek.patch` is scoped down by the
same change set: subtitle refresh seeks are now suppressed **only** on the
`disc` demuxer (a Blu-ray seek discards the H.264 parameter sets, which only
exist at the start of the m2ts stream). Regular mkv/mp4 files keep mpv's
native behaviour.

`mpv-041-vulkan-0012-hwdec-transient-retry.patch` stops a one-off hardware
decoding error from downgrading the whole file to software decoding. iOS
tears down the VideoToolbox session while the app is backgrounded, so the
first frame after returning fails with `-12903` (invalid session) and
`-12909` (output buffer null). `force_fallback()` records the hwdec in
`attempted_hwdecs`, and `select_and_set_hwdec()` skips every already
attempted method — a transient error was therefore treated exactly like
"this codec is unsupported" and mpv stayed on software decoding until the
file was reopened. When exactly one hwdec is selected, the patch retries it
up to three times with a freshly created session; the counter is reset on a
successful decode and on hwdec reconfiguration, so genuinely unsupported
files still fall back after the retries are exhausted.

## Verification method

Every "applies" claim above was produced by running
`git apply --check` against a real, pristine mpv 0.41.0 or FFmpeg 7.0.2 source
tree — not by inspection. For the two newly generated mpv patches the applied
result was additionally compared byte-for-byte (hash equality) against the
intended file.

## Note on `mpv-041-bluray-http.patch` scope

An earlier revision of this patch only added the HTTP reader inside
`stream_bluray.c` and the `.iso`/`.img` test in `bdmv_dir_stream_open()`. That
is not enough: `bdmv_dir_stream_open()` is registered for the `file` and `""`
protocols only, so a URL such as `https://host/123.iso` never reached it and
fell through to `stream_info_ffmpeg`. libavformat then probed the UDF
filesystem as raw MPEG-PS (`Found 'mpeg' at score=52`), which plays as a black
screen with a duration in the tens of hours.

The current version registers a dedicated `stream_info_bdmv_http` for the
`http`/`https` protocols, placed ahead of `stream_info_ffmpeg` in
`stream/stream.c`. It rejects well-known media/playlist/audio/subtitle
extensions by suffix before touching the network, so ordinary HTTP media
(including `.m3u8` HLS) is unaffected, and it returns `STREAM_UNSUPPORTED` on
any failure so libavformat still gets its chance.

## Blu-ray playback always started mid-title (fix in the same patch)

Symptom: both local and HTTP ISOs began playing 10-30 s in instead of at 0,
the OSD clock was offset, and `seek 0` did not reach the beginning. Reproduced
from a debug log:

```
[disc] reset to time: 12.716444              # on open
[disc] seek to: 0.000000                     # user seeks to 0
[disc] reset to time: 24.771200              # lands at 24.77 anyway
```

Root cause: `bd_tell_time()` does not report "position inside the selected
title". Right after a title is opened it already returns the playlist time of
the title's first clip (~12.7 s here; CLPI `presentation_start_time`, because
the first PES packet of a clip never carries PTS 0).
`STREAM_CTRL_GET_CURRENT_TIME` returned that value as if it were the playback
position, `demux_disc.c:reset_pts()` adopted it as the time base, and
`d_read_packet()` then shifted every timestamp by it.

Fix: `bd_seek_time(bd, 0)` immediately after `select_initial_title()`, exactly
as the mpv 0.36 build did. That rewinds libbluray to the true start of the title,
so the value `reset_pts()` reads afterwards is already 0 and no further
arithmetic is needed.

It also initialises libbluray's playback state. Skipping it is not harmless:
`bd_tell_time()` then keeps returning the first clip's start time for the whole
session, so every `seek` request collapses onto the same small value and seeking
appears to do nothing.

### Two earlier attempts that did NOT work (and why)

Both are documented because they look plausible and are easy to reintroduce.

1. **Sampling an offset in `select_initial_title()`.** Logged
   `Title starts at playlist time 0.000000` and changed nothing:
   `bd_tell_time()` keeps returning 0 until libbluray has consumed the first
   clip block, while `demux_disc.c:d_open()` reads one byte *before* calling
   `reset_pts()` and therefore sees the real 12.716444.

2. **Sampling the offset after the first successful `bd_read()` and subtracting
   it symmetrically** (`GET_CURRENT_TIME` minus offset, `SEEK_TO_TIME` plus
   offset). This worked for HTTP but not for a local `.iso`: the two transports
   reach the first read at different points, so `bd_tell_time()` was still 0 on
   the local path and the offset stayed 0. Worse, it was unnecessary — see
   above.

3. **Marking the bluray stream `seekable` and installing a no-op `seek`
   callback.** This broke seeking completely, local ISO included. The reason:
   `demux_lavf.c` derives `priv->pb->seekable` from `demuxer->seekable`, so once
   the stream claims to be byte-seekable, libavformat stops using the time-based
   `STREAM_CTRL_SEEK_TO_TIME` path and tries real byte seeks instead — which the
   shim silently "succeeded" without moving any data. Playback then hung on
   loading and the decoder was fed packets from the wrong offset (`non-existing
   PPS 0 referenced`, `error while decoding MB ...`).

The rule that follows from this: never make the bluray stream pretend to support
byte seeking. All repositioning must go through `bd_seek_time()`.
