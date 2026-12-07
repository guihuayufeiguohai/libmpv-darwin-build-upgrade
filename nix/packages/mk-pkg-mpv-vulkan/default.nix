{
  pkgs ? import ../../utils/default/pkgs.nix,
  os ? import ../../utils/default/os.nix,
  arch ? pkgs.callPackage ../../utils/default/arch.nix { },
}:

let
  name = "mpv-vulkan";
  packageLock = (import ../../../packages.lock.nix).mpv;
  inherit (packageLock) version;

  variants = import ../../utils/constants/variants.nix;
  oses = import ../../utils/constants/oses.nix;
  callPackage = pkgs.lib.callPackageWith {
    inherit pkgs os arch;
  };
  nativeFile = callPackage ../../utils/native-file/default.nix { };
  crossFile = callPackage ../../utils/cross-file/default.nix { };
  # mpv's Vulkan gate is
  #   cc.has_header_symbol('vulkan/vulkan_core.h', 'VK_VERSION_1_3',
  #                        dependencies: vulkan)
  # and it returns NO when the SDK include dir is not on the compiler's search
  # path, which silently kills features['vulkan'] -> 'Feature videotoolbox-pl
  # cannot be enabled'. Bake the -I straight into the cross file's built-in
  # options so the probe cannot depend on pkg-config cflags or on env CPATH.
  #
  # CoreVideo hides EVERY Metal type unless the deployment target is at least
  # 10.11 (CoreVideo.framework/Headers/CVBase.h):
  #
  #   #if COREVIDEO_SUPPORTS_IOSURFACE && (TARGET_OS_IPHONE ||
  #           (MAC_OS_X_VERSION_MIN_REQUIRED >= 101100)) && !TARGET_OS_WATCH
  #       #define COREVIDEO_SUPPORTS_METAL COREVIDEO_TRUE
  #   #else
  #       #define COREVIDEO_SUPPORTS_METAL COREVIDEO_FALSE
  #   #endif
  #
  # The stock cross file pins -mmacosx-version-min=10.9, so
  # COREVIDEO_SUPPORTS_METAL evaluates to FALSE, CVMetalTextureCache.h is never
  # pulled in, and hwdec_vt_pl.m dies with
  #   hwdec_vt.h:53:5: error: unknown type name 'CVMetalTextureCacheRef'
  #   hwdec_vt.h:54:5: error: unknown type name 'CVMetalTextureRef'
  #
  # 11.0 is the real floor for arm64 macOS, so nothing is lost.
  #
  # iOS needs the same treatment for a different reason: MoltenVK 1.4.2 is
  # built for iOS 15.0 (its framework Info.plist says MinimumOSVersion 15.0,
  # and linking it against a 12.0 target emits
  #   ld: warning: object file (...libMoltenVK.a...) was built for newer
  #   'iOS' version (15.0) than being linked (12.0)
  # which turns into a dyld failure on iOS 12-14 devices).
  #
  # Only the Vulkan cross file is rewritten: the shared cross-files/*.ini stay
  # at 12.0 / 10.9 so the OpenGL build keeps supporting older devices.
  #
  # Operates on the build-local cross-file.ini, never on $out: $out lives in
  # the read-only nix store, where `sed -i` cannot create its temp file
  # ("sed: couldn't open temporary file /nix/store/sedXXXX: Operation not
  # permitted").
  deploymentTargetFix =
    pkgs.lib.optionalString (os == oses.macos) ''
      sed -i 's/-mmacosx-version-min=10\.9/-mmacosx-version-min=11.0/g' cross-file.ini
      test "$(grep -c -- '-mmacosx-version-min=11.0' cross-file.ini)" = "1"
    ''
    + pkgs.lib.optionalString (os == oses.ios) ''
      sed -i 's/-miphoneos-version-min=12\.0/-miphoneos-version-min=15.0/g' cross-file.ini
      test "$(grep -c -- '-miphoneos-version-min=15.0' cross-file.ini)" = "1"
    '';
  crossFileVulkan = pkgs.runCommand "mk-cross-file-${os}-${arch}-vulkan.ini" { } ''
    # NOTE: '#' is the s/// delimiter on purpose - the pattern uses '|' for
    # alternation, so '|' cannot also be the delimiter.
    sed -E "s#^(c_args|cpp_args|objc_args|objcpp_args)( *= *)\[#\1\2['-I${vulkanSdk}/include', #" \
      ${crossFile} > cross-file.ini
    got=$(grep -c -- "-I${vulkanSdk}/include" cross-file.ini || true)
    if [ "$got" != "4" ]; then
      echo "cross-file: expected 4 injected -I flags, got $got" >&2
      cat cross-file.ini >&2
      exit 1
    fi

    ${deploymentTargetFix}
    cp cross-file.ini $out
  '';
  xctoolchainLipo = callPackage ../../utils/xctoolchain/lipo.nix { };
  vulkanSdk = callPackage ../mk-pkg-vulkan-sdk/default.nix { inherit os arch; };

  # These dependency packages are wired exactly like the baseline OpenGL
  # mk-pkg-mpv does (callPackage ... { }): no `variant` is forwarded to
  # libass/uchardet, because those do NOT accept a `variant` argument.
  # Forwarding it is what broke the stage-2 eval with
  # "function called with unexpected argument 'variant'".
  # (libbluray and ffmpeg DO accept variant and get it explicitly below.)
  #
  # FFmpeg is the exception and needs EXPLICIT variant/flavor:
  # this callPackage scope only carries pkgs/os/arch, while the OpenGL
  # mk-pkg-mpv scope also carries variant/flavor. Without explicit values
  # mk-pkg-ffmpeg8 falls back to utils/default/variant.nix = "audio", and the
  # audio flavour has NO h264/hevc decoders (meson.build's
  # audio_default_options, plus --disable-decoder=h264 in audio_full_options).
  # That would produce a libmpv which cannot decode video at all.
  #
  # It also moves the Vulkan route to FFmpeg 8.1.3 (isolated mk-pkg-ffmpeg8;
  # the shared 7.0.2 package stays for the OpenGL build).
  # `gplfull`: GPL libavfilter (loudnorm/eq/hue/unsharp/...) + every decoder.
  # TrollStore/self-use only — the resulting bundle is GPLv3.
  ffmpeg = callPackage ../mk-pkg-ffmpeg8/default.nix {
    variant = "video";
    flavor = "gplfull";
  };
  libplacebo = callPackage ../mk-pkg-libplacebo360/default.nix { };
  uchardet = callPackage ../mk-pkg-uchardet/default.nix { };
  libass = callPackage ../mk-pkg-libass/default.nix { };
  # Blu-ray .iso/.img playback. mpv-041-bluray-http.patch (applied above)
  # extends bdmv_dir_stream_open() with .iso/.img autodetection, but it is
  # dead code unless libbluray is actually linked and -Dlibbluray is on.
  # The OpenGL build enables it for variant=video; the Vulkan build needs it
  # too, otherwise already-supported Blu-ray images regress.
  libbluray = callPackage ../mk-pkg-libbluray/default.nix { variant = "video"; };

  nativeBuildInputs = [
    pkgs.meson
    pkgs.ninja
    pkgs.pkg-config
    pkgs.python3
    xctoolchainLipo
  ];

  pname = import ../../utils/name/package.nix name;
  src = callPackage ../../utils/fetch-tarball/default.nix (
    {
      name = "${pname}-source-${version}";
      inherit (packageLock) url;
    }
    // pkgs.lib.optionalAttrs (packageLock ? narHash) { inherit (packageLock) narHash; }
    // pkgs.lib.optionalAttrs (packageLock ? sha256) { inherit (packageLock) sha256; }
  );
  patchedSource = pkgs.runCommand "${pname}-patched-source-${version}" { } ''
    cp -r ${src} src
    export src=$PWD/src
    chmod -R 777 $src

    cd $src
    # Ported to mpv 0.41: audio tap + iOS shared-AVAudioSession refcounting.
    patch -p1 <${../../../patches/mpv-041-audiounit.patch}

    # Ported to mpv 0.41: HTTP/HTTPS Blu-ray streaming + autodetect.
    patch -p1 <${../../../patches/mpv-041-bluray-http.patch}

    # Vulkan render API for vo_libmpv (mpv_kit backends). These are the
    # private MPV_RENDER_API_TYPE_VULKAN extension that media_kit's new
    # TextureHW will drive. They REPLACE the GL renderer-selection patch used
    # by the OpenGL build (that patch conflicts with 0004).
    patch -p1 <${../../../patches/mpv-041-vulkan-0001-render-backend.patch}
    patch -p1 <${../../../patches/mpv-041-vulkan-0002-hwdec-extensions.patch}
    # Persistent pl_cache on the imported Vulkan pl_gpu. Without it every
    # fresh start recompiles all SPIR-V shaders (~0.4 s / a few dropped
    # frames); with it mpv_kit measured 0 dropped frames on later starts.
    # Same position as mpv_kit's own 0001->0002->0003->0004->0005 sequence.
    patch -p1 <${../../../patches/mpv-041-vulkan-0003-shader-cache.patch}
    patch -p1 <${../../../patches/mpv-041-vulkan-0004-gpu-next.patch}
    patch -p1 <${../../../patches/mpv-041-vulkan-0005-get-info.patch}

    # Register the Objective-C compiler unconditionally on darwin. mpv gates
    # add_languages('objc') on the macOS SDK probe, which needs xcrun, which
    # the nix sandbox does not have -> hwdec_vt_pl.m was compiled as C and
    # died on 'unknown type name CVMetalTextureCacheRef'.
    patch -p1 <${../../../patches/mpv-041-vulkan-0006-darwin-objc-language.patch}

    # 0007 (skip subtitle refresh-seek on disc) is superseded by 0016 below:
    # it existed only to avoid the disc seek that threw away SPS/PPS, and the
    # seek no longer does that once stream_rebase_position() resyncs the slave
    # demuxer. Refreshing subtitles on a disc now works through the normal path.

    # DO NOT re-add the pre-0.41 disc seek reset.
    #
    # The 0.36 build in libmpv-darwin-build-mpv0.36 deliberately deleted
    # demux_seek(p->slave, 0, ...) + stream_drop_buffers() and replaced them
    # with the slave's drop_buffers callback, because that low-level seek ends
    # up in stream_seek(s, 0) and, once forwarded to bd_seek(), drags libbluray
    # back to byte 0 of the ISO -- the UDF metadata area. Playback then
    # restarts around 13 s regardless of the requested position and the
    # sub-demuxer parses UDF sectors as mpegts, producing exactly the
    # "h264 corruption / VideoToolbox -12909 / Error decoding audio" chain
    # we have been chasing. mpv 0.41 already ships the drop_buffers callback,
    # so 0008 only re-introduced the harmful call. See bluray_autodetect_v036.patch
    # in the 0.36 build for the full write-up.

    # 0009 (SPS/PPS cache + injection) is dropped, not just disabled: it was a
    # workaround for the same root cause 0016 fixes, and its hand-rolled NAL
    # parser added noise on regular files ("psfix: wanted to inject but the
    # cache is empty" / "reject SPS, 1048 bytes") while doing nothing. 0014's
    # diagnostic trace has served its purpose and is removed too.

    # PGS/VobSub bitmaps are SDR graphics, but gpu-next's SUBBITMAP_BGRA path
    # inherits the video color space (ol->color = src->params.color). On
    # HDR/PQ/DV video the sRGB subtitle white is therefore interpreted as PQ
    # white -> dead white (super bright). --image-subs-hdr-peak only adjusts
    # the peak, not the transfer function, so it cannot fix this. Add
    # --image-subs-colorspace=video|sdr|auto (default video). App sets it to
    # "auto" so HDR keeps the bitmap in sRGB with an independent white level.
    # Ref: upstream mpv issue #18286.
    patch -p1 <${../../../patches/mpv-041-vulkan-0010-pgs-colorspace.patch}

    # Subtitles: PGS/VobSub bitmaps only carry the "show" command at the start
    # of a line. The default preroll window is 1s (and in "index" mode it is
    # only used when the file carries a duration index), so seeking into the
    # middle of a line skips that line's packet and nothing shows until the
    # next line arrives. Enable preroll on every seek and widen it to 10s,
    # which is the value mpv already uses for the duration-index path.
    patch -p1 <${../../../patches/mpv-041-vulkan-0011-mkv-subtitle-preroll.patch}

    # 0013 (replaces 0012): after a hardware decode error, give the decoder a
    # bounded grace window instead of counting every subsequent failure.
    # iOS invalidates the VideoToolbox session while backgrounded; mpv then
    # rebuilds the decoder before it executes the exact seek it queues, so the
    # empty session is fed non-IDR frames that all fail with -12909. Counting
    # them spends the whole software-fallback budget before the seek can run --
    # the actual root cause of "pinned to software after resume". 0012's
    # synchronous retry loop made it worse by never yielding to the playloop.
    patch -p1 <${../../../patches/mpv-041-vulkan-0013-hwdec-error-grace.patch}

    # 0015: the hwdec-change seek must be a keyframe seek, not an exact/hr
    # seek. On the disc demuxer hr-seek makes the demux cache join fail for the
    # video stream ("stream 0: no join point found") and playback restarts with
    # video=eof -- the Blu-ray "resume freezes on the last frame" bug.
    patch -p1 <${../../../patches/mpv-041-vulkan-0015-hwdec-keyframe-seek.patch}

    # 0016: add stream_rebase_position() and call it after a Blu-ray seek.
    # A BD seek swaps the whole byte stream; without resetting pos the slave
    # demuxer (mpegts via lavf) carries its parser state and the SPS/PPS
    # parsed before the seek across it, so the first frames after landing fail
    # to decode. This is the root cause behind 0007/0009 (ported from mpv_kit
    # 0.41, v0.1.0-dev.9).
    patch -p1 <${../../../patches/mpv-041-vulkan-0016-bd-seek-rebase.patch}

    # NOTE: do NOT map bd_tell_time/bd_seek_time through CLIP_INFO in_time/
    # start_time here. bd_tell_time() already returns playlist time (0-based),
    # and bd_seek_time() already accepts playlist time. A first attempt
    # (0017) subtracted in_time and produced a hugely negative base_time
    # ("reset to time: -4185") that pinned the progress bar to 0:00 and broke
    # seeks (they landed past EOF -> decode failures -> software fallback).
    # The 12 s start offset, if it reappears, is a separate issue, not a
    # bd_tell_time domain problem.

    # 0018: on non-seekable streams (libbluray), av_seek_frame(-1) in
    # demux_drop_buffers_lavf is a no-op and leaves the avio position stale, so
    # after a disc seek the mpegts demuxer reuses the pre-seek SPS/PPS and
    # VideoToolbox fails every frame with -12909 -> software fallback. Resync
    # avio to stream_tell() (which 0016 zeroes) so mpegts detects the jump.
    # Ported from mpv_kit 0.41 demux_lavf.c.
    patch -p1 <${../../../patches/mpv-041-vulkan-0018-lavf-drop-buffers-avio-resync.patch}

    cd -

    cp -r $src $out
  '';
  # mpv ships helper scripts invoked by meson itself, most importantly
  # TOOLS/macos-sdk-version.py:
  #   macos_sdk_version_py = find_program(.../TOOLS/macos-sdk-version.py,
  #                                     required: true)
  #   macos_sdk_info = run_command(macos_sdk_version_py, check: true)
  # Its shebang is '#!/usr/bin/env python3', which the nix sandbox cannot
  # resolve, so meson dies with
  #   ERROR: Unhandled python OSError. This is probably not a Meson bug, but
  #   an issue with your build environment.
  # Rewrite every shebang to a store path (same helper the OpenGL build uses).
  fixedSource = callPackage ../../utils/patch-shebangs/default.nix {
    name = "${pname}-fixed-source-${version}";
    src = patchedSource;
    inherit nativeBuildInputs;
  };
in

pkgs.stdenvNoCC.mkDerivation {
  name = "${pname}-${os}-${arch}-${version}";
  pname = pname;
  inherit version;
  src = fixedSource;
  dontUnpack = true;
  enableParallelBuilding = true;
  inherit nativeBuildInputs;
  # libbluray ships lib/libbluray.a + lib/pkgconfig/libbluray.pc, so having it
  # in buildInputs makes meson's dependency('libbluray') resolve via the
  # pkg-config wrapper. Required for the .iso/.img Blu-ray autodetect patch.
  # vulkanSdk is a buildInput so nixpkgs' pkg-config wrapper puts its
  # lib/pkgconfig on PKG_CONFIG_PATH: mpv's meson resolves Vulkan exclusively
  # through `dependency('vulkan', version: '>= 1.3.238')`, and without a
  # vulkan.pc that lookup fails silently and Vulkan is dropped from the build.
  buildInputs =
    [ ffmpeg libplacebo libass uchardet vulkanSdk libbluray ];
  configurePhase = ''
    set -o pipefail

    export CFLAGS="-I${vulkanSdk}/include $CFLAGS"
    export CXXFLAGS="-I${vulkanSdk}/include $CXXFLAGS"
    # Same reason as libplacebo: make the SDK include dir reachable through the
    # compiler's own search path (CPATH), independent of meson's handling of
    # env CFLAGS in a cross build.
    export CPATH="${vulkanSdk}/include:$CPATH"
    # Belt and braces: the pkg-config wrapper already adds the buildInputs'
    # pkgconfig dirs, but spell the Vulkan SDK out so the lookup cannot depend
    # on setup-hook ordering.
    export PKG_CONFIG_PATH="${vulkanSdk}/lib/pkgconfig:$PKG_CONFIG_PATH"

    DISABLE_ALL_OPTIONS=(
      # mpv's own GPL sources (vo_x11/vo_vdpau/ao_jack/...) are not built on
      # iOS, but keep it on so `List of enabled features` reports `gpl` and
      # matches the GPL libavfilter we now link against.
      -Dgpl=true -Dcplayer=false -Dlibmpv=false -Dbuild-date=false
      -Dtests=false -Dfuzzers=false

      -Dcdda=disabled -Dcplugins=disabled -Ddvbin=disabled -Ddvdnav=disabled
      -Diconv=disabled -Djavascript=disabled -Dlcms2=disabled
      -Dlibarchive=disabled -Dlibavdevice=disabled
      # Blu-ray .iso/.img support (mpv-041-bluray-http.patch)
      -Dlibbluray=enabled
      -Dlua=disabled -Dpthread-debug=disabled -Drubberband=disabled
      -Dsdl2-gamepad=disabled -Duchardet=disabled -Duwp=disabled
      -Dvapoursynth=disabled -Dvector=disabled -Dwin32-threads=disabled
      -Dx11-clipboard=disabled -Dzimg=disabled -Dzlib=disabled

      -Daaudio=disabled -Dalsa=disabled -Daudiotrack=disabled
      -Daudiounit=disabled -Davfoundation=disabled -Dcoreaudio=disabled
      -Djack=disabled -Dopenal=disabled -Dopensles=disabled -Doss-audio=disabled
      -Dpipewire=disabled -Dpulse=disabled -Dsdl2-audio=disabled
      -Dsndio=disabled -Dwasapi=disabled

      -Dcaca=disabled -Dcocoa=disabled -Dd3d11=disabled -Ddirect3d=disabled
      -Ddrm=disabled -Degl=disabled -Degl-android=disabled -Degl-angle=disabled
      -Degl-angle-lib=disabled -Degl-angle-win32=disabled -Degl-drm=disabled
      -Degl-wayland=disabled -Degl-x11=disabled -Dgbm=disabled
      -Dgl=disabled -Dgl-cocoa=disabled -Dgl-dxinterop=disabled
      -Dgl-win32=disabled -Dgl-x11=disabled -Ddmabuf-wayland=disabled
      -Djpeg=disabled -Dsdl2-video=disabled -Dshaderc=disabled -Dsixel=disabled
      -Dspirv-cross=disabled -Dplain-gl=disabled -Dvdpau=disabled
      -Dvdpau-gl-x11=disabled -Dvaapi=disabled -Dvaapi-drm=disabled
      -Dvaapi-wayland=disabled -Dvaapi-x11=disabled
      # Vulkan context support (the whole point of this build)
      -Dvulkan=enabled
      -Dwayland=disabled -Dx11=disabled -Dxv=disabled

      -Dandroid-media-ndk=disabled -Dcuda-hwaccel=disabled
      -Dcuda-interop=disabled -Dd3d-hwaccel=disabled -Dd3d9-hwaccel=disabled
      -Dgl-dxinterop-d3d9=disabled -Dios-gl=disabled
      # hwdec via libplacebo (VideoToolbox -> Vulkan frames)
      -Dvideotoolbox-gl=disabled -Dvideotoolbox-pl=enabled

      -Dmacos-10-15-4-features=disabled -Dmacos-11-features=disabled
      -Dmacos-11-3-features=disabled -Dmacos-12-features=disabled
      -Dmacos-cocoa-cb=disabled -Dmacos-media-player=disabled
      -Dmacos-touchbar=disabled -Dswift-build=disabled -Dswift-flags=
      -Dhtml-build=disabled -Dmanpage-build=disabled -Dpdf-build=disabled
    )

    COMMON_OPTIONS=(
      -Dlibmpv=true -Dbuild-date=true -Diconv=enabled
    )
    COMMON_VIDEO_OPTIONS=(
      -Duchardet=enabled -Dzlib=enabled
    )

    OPTIONS=("''${DISABLE_ALL_OPTIONS[@]}")
    OPTIONS+=("''${COMMON_OPTIONS[@]}")
    OPTIONS+=("''${COMMON_VIDEO_OPTIONS[@]}")

    if [ "${os}" == "${oses.macos}" ]; then
      # macOS Vulkan route: no Cocoa window / Swift bridging (mpv_kit renders
      # through the Vulkan render API). CoreAudio for sound.
      OPTIONS+=(-Dcoreaudio=enabled)
    elif [ "${os}" == "${oses.ios}" ]; then
      OPTIONS+=(-Daudiounit=enabled)
    fi

    meson setup build $src \
      --native-file ${nativeFile} \
      --cross-file ${crossFileVulkan} \
      --prefix=$out \
      "''${OPTIONS[@]}" |
      tee configure.log || true

    if [ ! -f build/config.h ]; then
      echo "=== meson setup FAILED ===" >&2
      echo "pkg-config --cflags vulkan: $(pkg-config --cflags vulkan 2>&1)" >&2
      echo "CPATH=$CPATH" >&2
      echo "--- vulkan probe as meson ran it ---" >&2
      grep -B8 'vulkan_core.h' build/meson-logs/meson-log.txt 2>/dev/null | tail -n 30 >&2 || true
      exit 1
    fi

    # ---- post-configure assertions --------------------------------------
    # mpv only emits "#define HAVE_<FEATURE> 1" when EVERY prerequisite was
    # found, and it degrades silently: a missing vulkan.pc, or a libplacebo
    # configured without Vulkan (pl_has_vulkan=0 in libplacebo.pc), produces a
    # perfectly "successful" build whose libmpv has no Vulkan render API.
    # Never ship such an artifact - fail here with a readable message instead.
    echo "--- mpv feature summary (vulkan route) ---"
    grep -E '^#define HAVE_(VULKAN|LIBPLACEBO|VIDEOTOOLBOX_PL|GL|EGL|IOS_GL|COCOA) ' \
      build/config.h || true
    for feature in VULKAN LIBPLACEBO VIDEOTOOLBOX_PL; do
      if ! grep -qE "^#define HAVE_$feature +1" build/config.h; then
        echo "error: mpv was configured without $feature" >&2
        echo "       see build/meson-logs/meson-log.txt (not kept on failure)" >&2
        exit 1
      fi
    done
  '';
  buildPhase = ''
    meson compile -vC build
  '';
  installPhase = ''
    meson install -C build
    mkdir -p $out/share/mpv
    cp configure.log $out/share/mpv/
  '';
}
