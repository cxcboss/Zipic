# Compression benchmark

Compare the public 1.1.0 core with 1.1.1 using identical ImageIO input, output settings and installed optional encoders. Requires macOS, Swift, Pillow, NumPy, sips, and cwebp. No user photos or network services.

1. Create a temporary workspace and a separate, clean v1.1.0 checkout. Run `python3 scripts/benchmark/fixtures.py /path/to/existing-fixtures-directory`.
2. In that fixture directory run `sips -s format heic field.jpg --out field.heic` and `cwebp -quiet -q 83 graphic.png -o graphic.webp`.
3. Compile both cores with `swiftc -O -parse-as-library <checkout>/Sources/TuyaCore/*.swift scripts/benchmark/Bench.swift -o /tmp/bench-<version>` (use the 1.1.1 Bench.swift for both). The driver measures engine work, not localized UI text.
4. Run each binary with `/tmp/bench-<version> <fixtures-dir> <new-output-dir>`. Alternate the first binary over five pairs, one fresh output directory per invocation. Timing is per-job wall time, excludes fixture generation, result copying and validation. Compare the output bytes as well as file size, dimensions, time, and whether a file was actually written.

## One measured run

Apple M1 Max, macOS 27.3, release optimization, JPEG/WebP helpers available. 3,000×2,000 synthetic photo-like image and 2,200×1,400 transparent graphic, including converted WebP/HEIC inputs. Median seconds across five paired runs:

| Job | 1.1.0 | 1.1.1 | Output |
|---|---:|---:|---|
| Default JPEG | 0.357 | 0.369 | same bytes |
| Opaque PNG → WebP | 0.920 | 0.641 | same bytes (813,296) |
| Transparent PNG | 0.040 | 0.041 | same bytes |
| WebP → PNG | 0.054 | 0.056 | same bytes |
| HEIC → 1,400px JPEG | 0.201 | 0.222 | same bytes |
| JPEG already under 4 MiB, original format | 0.598 | 0.015 | new version keeps source bytes exactly |
| PNG → JPEG, 64 KiB target | 0.756 | 0.580 | same bytes (33,242), same 2,187×1,458 |
| PNG → JPEG, 350 KiB target | 0.292 | 0.293 | same bytes |

Median sum of the eight jobs per run: **3.177s → 2.169s (~1.47×)**. Direct preservation avoids an unnecessary additional lossy generation, so do not describe the ~39× already-within-target case as encoder throughput. Of the seven re-encoded outputs all seven matched byte-for-byte in this fixture set. Other machines, content, system encoders or helper versions may differ; several ordinary cases were unchanged or slower. No universal speedup claim.
