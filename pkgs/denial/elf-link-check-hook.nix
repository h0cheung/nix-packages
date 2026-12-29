# Setup hook that verifies every ELF binary and shared object in $out against
# nixpkgs' dynamic linker (`ldd -r`), catching missing sonames, symbol versions
# newer than nixpkgs' glibc/libraries (e.g. `GLIBC_2.xx not found`), and
# undefined symbols in executables at build time.
{
  makeSetupHook,
  glibc,
  patchelf,
  findutils,
  gnugrep,
}:

makeSetupHook {
  name = "elf-link-check-hook";
  substitutions = {
    ldd = "${glibc.bin}/bin/ldd";
    patchelf = "${patchelf}/bin/patchelf";
    find = "${findutils}/bin/find";
    grep = "${gnugrep}/bin/grep";
  };
} (
  builtins.toFile "elf-link-check-hook.sh" ''
    elfLinkCheck() {
      if [ -n "''${dontElfLinkCheck:-}" ]; then
        return
      fi

      local failed=0
      local f out
      while IFS= read -r -d "" f; do
        isELF "$f" || continue

        # Skip non-native or static ELFs (e.g. eBPF objects, static binaries).
        out="$(@ldd@ -r "$f" 2>&1 || true)"
        if printf '%s\n' "$out" | @grep@ -qE "not a dynamic executable|statically linked"; then
          continue
        fi

        if printf '%s\n' "$out" | @grep@ -qE "not found|version \`.*' not found"; then
          echo "elfLinkCheck: missing library or symbol version in $f:" >&2
          printf '%s\n' "$out" >&2
          failed=1
          continue
        fi

        # Check undefined symbols strictly on executables (those with PT_INTERP);
        # plugin-style shared objects may intentionally resolve symbols from a host binary.
        if @patchelf@ --print-interpreter "$f" >/dev/null 2>&1; then
          if printf '%s\n' "$out" | @grep@ -q "undefined symbol:"; then
            echo "elfLinkCheck: undefined symbol in executable $f:" >&2
            printf '%s\n' "$out" >&2
            failed=1
          fi
        fi
      done < <(@find@ "$out" -type f -print0)

      if [ "$failed" -ne 0 ]; then
        exit 1
      fi
    }

    postFixupHooks+=(elfLinkCheck)
  ''
)
