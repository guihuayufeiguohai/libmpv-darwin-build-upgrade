{
  pkgs ? import ../default/pkgs.nix,
}:

# autotools (configure + libtool) looks for ar/ranlib/nm/lipo on $PATH; it
# does NOT read meson's cross-file [binaries]. libass/libxml2 build through
# meson's unstable-external_project, so their configure runs without the
# xctoolchain tools on PATH and libtool fails to create convenience archives
# ("CCLD libass_internal.la" -> Error 1). Put the xctoolchain binutils on
# PATH the same way lipo.nix does for meson's darwin_get_object_archs().
pkgs.runCommand "mk-xctoolchain-binutils" { } ''
  mkdir -p $out/bin
  xc=${pkgs.darwin.xcode}/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin
  for t in ar ranlib nm lipo otool install_name_tool; do
    ln -s $xc/$t $out/bin/$t
  done
''
