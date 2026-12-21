# Vendored platform provenance

The benchmark platform derives from `roc-platform-template-zig` release
1.1.0, commit `7aee8ac`. See the [upstream license](UPSTREAM_LICENSE).
The local Zig host measures monotonic time and allocator traffic between
explicit markers.

The list allocator initializes the backing element count as specified by
`src/glue/src/ZigGlue.roc` at Roc commit `a520eed`. Run `zig build test`
from this directory to check argument lists with inline and heap strings.

## Linux PIE startup and runtime

Linux builds select musl for both native and cross-compiled hosts.
Position-independent executables need startup code that relocates stored
pointers. See the [Roc platform target contract](https://github.com/roc-lang/roc/blob/a520eed/docs/langref/modules.md).

The `rcrt1.o` and `libc.a` files come from the
[basic-cli 0.29.0 release](https://github.com/roc-lang/basic-cli/releases/tag/0.29.0),
bundle `9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC`.
Check both files for each target against the
[archive inventory](../../scripts/admit_release_sources.py).
Keep the [runtime licenses](runtime-licenses/) with the files.

| Input | Bytes | SHA-256 |
| --- | ---: | --- |
| `x64musl/rcrt1.o` | 11704 | `4594f82520509e2abdae76fedb2eb07887c1e1068f3b8fc167892e08706ea7e8` |
| `x64musl/libc.a` | 8538374 | `0575ab9542e6faa7f09271478a6b257e6f44334d9c8cd605d94453e52d6f3711` |
| `arm64musl/rcrt1.o` | 12008 | `bcc4ddca200e6a8a0069a3f4a3066414f150c55f68802d973506ef440cf36c31` |
| `arm64musl/libc.a` | 9016108 | `29422237a038f967575982f49520716d56220099f2d397704d94d024bf17b21e` |
