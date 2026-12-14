# GTK3 global menu exporter module (appmenu-gtk-module) with Wayland/KWin support,
# built from vala-panel-appmenu along with its matching appmenu-glib-translator.
{
  lib,
  stdenv,
  meson,
  ninja,
  pkg-config,
  vala,
  gobject-introspection,
  wayland-scanner,
  glib,
  gdk-pixbuf,
  gtk3,
  wayland,
  wayland-protocols,
  src,
  version ? "26.11.1",
}:

let
  appmenuGlibTranslator = stdenv.mkDerivation {
    pname = "appmenu-glib-translator";
    inherit version;
    src = "${src}/subprojects/appmenu-glib-translator";

    nativeBuildInputs = [
      meson
      ninja
      pkg-config
      vala
      gobject-introspection
      glib
    ];

    buildInputs = [
      glib
      gdk-pixbuf
    ];
  };
in
stdenv.mkDerivation (finalAttrs: {
  pname = "appmenu-gtk3-module";
  inherit version;
  src = "${src}/subprojects/appmenu-gtk-module";

  postPatch = ''
    # Install module under $out/lib instead of gtk3's read-only store libdir
    substituteInPlace src/gtk-3.0/meson.build \
      --replace-fail "gtk3.get_variable(pkgconfig:'libdir')" "get_option('libdir')"
  '';

  nativeBuildInputs = [
    meson
    ninja
    pkg-config
    wayland-scanner
    glib
  ];

  # Deliberately omit systemd so data/meson.build does not try to install a unit
  # into systemd's read-only store prefix.
  buildInputs = [
    glib
    gtk3
    wayland
    wayland-protocols
    appmenuGlibTranslator
  ];

  mesonFlags = [
    "-Dgtk=3"
    "-Dwayland=true"
    "-Dtests=false"
    "-Dgtk_doc=false"
  ];

  # Keep compiled GSettings schema in its own Nixpkgs-style gsettings-schemas tree
  # so org.appmenu.gtk-module is always discoverable via XDG_DATA_DIRS without colliding
  # with other packages' share/glib-2.0/schemas.
  postInstall = ''
    schemaDir="$out/share/gsettings-schemas/${finalAttrs.pname}-${finalAttrs.version}/glib-2.0/schemas"
    mkdir -p "$schemaDir"
    mv "$out/share/glib-2.0/schemas"/* "$schemaDir/"
    rmdir "$out/share/glib-2.0/schemas" "$out/share/glib-2.0" 2>/dev/null || true
    glib-compile-schemas "$schemaDir"
  '';

  passthru = {
    modulePath = "${finalAttrs.finalPackage}/lib/gtk-3.0/modules/libappmenu-gtk-module.so";
    gsettingsSchemaDir = "${finalAttrs.finalPackage}/share/gsettings-schemas/${finalAttrs.pname}-${finalAttrs.version}";
  };

  meta = {
    description = "GTK3 module that exports application menus over DBusMenu / KWin Wayland";
    homepage = "https://gitlab.com/vala-panel-project/vala-panel-appmenu";
    license = lib.licenses.lgpl3Plus;
    platforms = lib.platforms.linux;
  };
})
