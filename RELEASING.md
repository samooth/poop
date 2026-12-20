# Releasing

1. Bump the version in `src/main.zig` (`const version = "x.y.z";`) and commit.
2. Check that both supported Zig versions pass:
   ```sh
   zig build test            # with 0.16.0 and 0.17.0
   ```
3. Tag (signed, like the commits) and push:
   ```sh
   git tag -s vX.Y.Z -m "poop X.Y.Z"
   git push origin vX.Y.Z
   ```
4. The `release` workflow then:
   - builds every target (`zig build -Doptimize=ReleaseFast -Dtarget=...`),
   - fails if `poop --version` does not match the tag,
   - packages `poop-<tag>-<os>-<arch>` archives with the binary, the man page
     and the translated readmes,
   - publishes them on a GitHub release with generated notes.

The release assets are Linux (x86, x86_64, aarch64, riscv64), macOS (aarch64)
and Windows (x86_64). Android binaries are not published: they are built on
demand with the NDK (see the readme).
