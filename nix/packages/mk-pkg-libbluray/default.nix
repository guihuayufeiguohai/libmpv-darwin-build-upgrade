{ pkgs ? import ../../utils/default/pkgs.nix
, os ? import ../../utils/default/os.nix
, arch ? pkgs.callPackage ../../utils/default/arch.nix { }
, variant ? import ../../utils/default/variant.nix
}:
let
  name = "libbluray";
  packageLock = (import ../../../packages.lock.nix).${name};
  inherit (packageLock) version;

  callPackage = pkgs.lib.callPackageWith { inherit pkgs os arch variant; };
  nativeFile = callPackage ../../utils/native-file/default.nix { };
  crossFile = callPackage ../../utils/cross-file/default.nix { };
  # meson's darwin_get_object_archs() shells out to a bare `lipo` from $PATH
  # when find_library() resolves libudfread; without this `meson setup` dies
  # with FileNotFoundError: 'lipo' (same fix as libplacebo/freetype/mpv).
  xctoolchainLipo = callPackage ../../utils/xctoolchain/lipo.nix { };
  # libbluray 1.5.1 links libudfread via pkg-config (dependency('libudfread',
  # version: '>= 1.2.0') is required), so it has to be in buildInputs.
  libudfread = callPackage ../mk-pkg-libudfread/default.nix { };

  pname = import ../../utils/name/package.nix name;
  src = callPackage ../../utils/fetch-tarball/default.nix {
    name = "${pname}-source-${version}";
    inherit (packageLock) url sha256;
  };
  # libbluray 1.5.1's darwin branch links DiskArbitration (macOS-only) and
  # compiles mount_darwin.c; iOS has neither. Drop them for the generic
  # mount.c + CoreFoundation only.
  patchedSource = pkgs.runCommand "${pname}-patched-source-${version}" { } ''
    cp -r ${src} src
    export src=$PWD/src
    chmod -R 777 $src
    cd $src
    patch -p1 <${./libbluray-1.5.1-no-diskarbitration.patch}
    cd -
    cp -r $src $out
  '';
in
pkgs.stdenvNoCC.mkDerivation {
  name = "${pname}-${os}-${arch}-${variant}-${version}";
  pname = pname;
  inherit version;
  src = patchedSource;
  dontUnpack = true;
  enableParallelBuilding = true;
  nativeBuildInputs = [
    pkgs.meson
    pkgs.ninja
    pkgs.pkg-config
    xctoolchainLipo
  ];
  buildInputs = [ libudfread ];
  configurePhase = ''
    meson setup build $src \
      --native-file ${nativeFile} \
      --cross-file ${crossFile} \
      --prefix=$out \
      -Ddefault_library=static \
      -Denable_docs=false \
      -Denable_tools=false \
      -Denable_devtools=false \
      -Denable_examples=false \
      -Dbdj_jar=disabled \
      -Dfreetype=disabled \
      -Dfontconfig=disabled \
      -Dlibxml2=disabled \
      -Dembed_udfread=false
  '';
  buildPhase = ''
    meson compile -vC build
  '';
  installPhase = ''
    meson install -C build
  '';
}
