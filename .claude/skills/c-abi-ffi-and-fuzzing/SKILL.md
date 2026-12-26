---
name: c-abi-ffi-and-fuzzing
description: Maintain zig-video's versioned C99 ABI (src/capi.zig, include/zig_video.h), Bun FFI binding (ts/index.ts), deterministic fuzzer (tools/fuzz.zig), benchmarks, and release builds. Use when running zig build lib, bun test ts, zig build fuzz, zig build bench, or zig build release.
---

# C ABI, Bun FFI, fuzzing, and releases for zig-video

## 1. Build and verify commands

```bash
zig build test --summary all
zig build lib -Doptimize=fast          # static + shared libzig-video + include/zig_video.h
bun test ts                            # Bun FFI tests against zig-out
zig build fuzz -Dfuzz-iterations=100000 -Dfuzz-seed=1
zig build bench -- zig-out/bench.json
zig build release                      # cross-compiled CLI release binaries
bun scripts/check-pin.ts
```

## 2. Fuzzing & ABI discipline

- Whenever adding or hardening a container, codec config record, subtitle, or
  streaming parser, add a deterministic fuzz target entry in
  [`tools/fuzz.zig`](../../../tools/fuzz.zig) and run `zig build fuzz` under
  both Debug and `-Doptimize=safe`.
- Keep [`src/capi.zig`](../../../src/capi.zig), [`include/zig_video.h`](../../../include/zig_video.h),
  and [`ts/index.ts`](../../../ts/index.ts) strictly synchronized.
- Push small conventional commits directly to `origin/main` as the human author,
  with no `Co-Authored-By` trailers.
