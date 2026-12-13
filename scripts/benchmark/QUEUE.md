# Zipic 1.2.0: same queue, same files

Use a clean checkout of v1.1.1 (d90dff8c) and the candidate on the same Apple Silicon host. With Xcode 27.2 selected, run:

    xcrun swift test -c release --no-parallel
    ZIPIC_RELEASE_SDK=27.2 ./build_app.sh
    ZIPIC_RELEASE_SDK=27.2 ./scripts/verify_release.sh
    python3 scripts/benchmark/compare.py /path/to/clean-v1.1.1 --pairs 10

The comparison adds a test driver only to temporary copies of both packages. It runs the shipping AppState import path, actual previews and ImageIO encoders, alternates trial order, and verifies unchanged inputs and the same format, dimensions, byte count, keep/write decision and SHA-256 for every result. Fixtures are eight generated 2048 × 1360 images. Tools such as jpegtran must be identical on both sides. No user photos, network uploads or dependencies to install.

The table separates a single default JPEG, eight JPEG/PNG inputs exported to JPEG, and a PNG converted to a 64 KiB JPEG. Duplicate admission with 512 items measures only 50 repeated UI import calls, never compression speed. The 3 ms main-actor poll estimates a scheduling delay, not display FPS. Peak RSS includes the test process and excludes external helper processes. Ten pairs are a local sample; nearest-rank p95 is the maximum at this sample count. Do not extrapolate these timings to other apps, codecs or hardware.

On a disposable Actions runner, run the separate step with --launch-only after both archives have been verified. It probes fresh processes from both extracted ZIPs. It measures the first visible, normally sized window from the child PID without capturing screen pixels. Without a GUI session, it emits a warning before starting an app and reports no timing. On a GUI host, a crash, timeout or missing workbench fails the launch step. A visible workbench on a real Mac remains a release requirement. This is not a cold filesystem or a substitute for real keyboard, drag-and-drop and browser acceptance.

For manual verification: open the extracted app, drag a mixed set, append files and cancel; start again and restore a deliberately overwritten test file. Confirm EXIF orientation, transparent edges, GIF timing and original files. With an isolated test account, verify the App menu update check and the direct ZIP in the default browser. Only the ZIP is a public release asset. A local signature is not Apple notarization.
