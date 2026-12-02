# FFmpegVideoWriter

`FFmpegVideoWriter` is a MATLAB handle class with a `VideoWriter`-like frame-writing API. It streams raw RGB bytes from MATLAB directly into FFmpeg's standard input:

```text
getframe / uint8 RGB -> buffered pipe -> FFmpeg -> encoded video
```

The writer streams directly to the encoder. Its working storage consists of the current frame, a stream buffer, and a temporary diagnostic log.

## Requirements

- MATLAB R2021a or later with Java enabled.
- A separate FFmpeg installation. The default H.264 MP4 settings require a build with the `libx264` encoder. If you supply your own `FFmpegOptions`, your build needs the encoders and filters those options select.
- macOS, Linux, or Windows. Java `ProcessBuilder` passes paths containing spaces as individual arguments.

## Install FFmpegVideoWriter

Download `FFmpegVideoWriter.mltbx` from the [GitHub Releases page](https://github.com/louis1642/FFmpegVideoWriter/releases) and open it in MATLAB. Follow the FFmpeg setup below to configure the encoder.

## Set up FFmpeg

Install FFmpeg using your platform's package manager or a build listed on the [FFmpeg download page](https://ffmpeg.org/download.html). The writer resolves a bare name such as `"ffmpeg"` using the `PATH` visible to MATLAB. On Windows the search uses absolute `PATH` entries. To select a specific installation, set `FFmpegPath` to its full path.

### Add FFmpeg to `PATH` in MATLAB

In a macOS Terminal, locate FFmpeg with `which ffmpeg`. If it prints `/opt/homebrew/bin/ffmpeg`, run this in the MATLAB Command Window:

```matlab
setenv('PATH', ['/opt/homebrew/bin' pathsep getenv('PATH')]);
FFmpegVideoWriter.isFFmpegAvailable()
```

In Windows Command Prompt, locate FFmpeg with `where ffmpeg`. If that command finds nothing, locate `ffmpeg.exe` in the `bin` folder where you extracted FFmpeg. For example, if the executable is `C:\Program Files\FFmpeg\bin\ffmpeg.exe`, run this in MATLAB:

```matlab
setenv('PATH', ['C:\Program Files\FFmpeg\bin' pathsep getenv('PATH')]);
FFmpegVideoWriter.isFFmpegAvailable()
```

Use the directory containing the executable in each case. `pathsep` supplies the platform's separator, and the availability check should return logical `1`. The `setenv` change lasts for the current MATLAB session. To make it apply each time MATLAB starts, put the `setenv` line in your `startup.m`.

### Use an explicit executable path

If the availability check still returns logical `0`, pass the full executable path through `FFmpegPath`, including `ffmpeg.exe` on Windows. Pass paths with spaces as a single MATLAB string.

```matlab
ffmpegPath = "/opt/homebrew/bin/ffmpeg";
% ffmpegPath = "C:\Program Files\FFmpeg\bin\ffmpeg.exe";
FFmpegVideoWriter.isFFmpegAvailable(ffmpegPath)

writer = FFmpegVideoWriter("output.mp4", "FFmpegPath", ffmpegPath);
```

`isFFmpegAvailable` checks whether MATLAB can launch the executable and whether `ffmpeg -version` succeeds within 10 seconds. To check for the default encoder, run `ffmpeg -hide_banner -encoders` in a terminal and look for `libx264`. On Linux, the writer removes MATLAB's `LD_LIBRARY_PATH` from the FFmpeg child environment to prevent MATLAB's bundled libraries from overriding system libraries.

For an end-to-end check, run [`example_direct_rgb.m`](examples/example_direct_rgb.m) with `FFmpegVideoWriter` on the MATLAB path. Set `ffmpegPath` at the top of the example to the value that worked above. The example uses the default encoder, prints the path to a five-second MP4 in the temporary directory, and runs without a figure. Play the MP4 to confirm the setup.

## Basic usage

```matlab
writer = FFmpegVideoWriter("sine_wave.mp4");
writer.FrameRate = 60;
open(writer);

fig = figure;
for k = 1:300
    x = linspace(0, 2*pi, 1000);
    plot(x, sin(x + 2*pi*k/300));
    ylim([-1.1 1.1]);
    drawnow;
    writeVideo(writer, getframe(fig));
end
close(writer);
```

`open` normally enters a ready state without launching FFmpeg. The first call to `writeVideo` reads the actual pixel dimensions from `cdata`, starts FFmpeg, and writes the frame. This is reliable with Retina/high-DPI figures, whose captured size can differ from their nominal MATLAB `Position`.

Use `onCleanup` when frame generation may fail:

```matlab
writer = FFmpegVideoWriter("result.mp4", "Overwrite", true);
open(writer);
finishVideo = onCleanup(@() close(writer));

for k = 1:100
    rgb = uint8(randi([0 255], 240, 320, 3));
    writeVideo(writer, rgb);
end

close(writer);             % reports any FFmpeg error
clear finishVideo          % the repeated close is harmless
```

The destructor also attempts graceful finalization and suppresses errors because MATLAB destructors cannot reliably report them. Call `close` explicitly when diagnostics matter. A partial video containing all complete frames is normally finalized if cleanup runs after an unrelated MATLAB error.

## Constructor and properties

```matlab
writer = FFmpegVideoWriter(filename)
writer = FFmpegVideoWriter(filename, Name, Value, ...)
```

Supported name-value properties are:

| Property | Default | Meaning |
|---|---:|---|
| `Filename` | required | Output path. |
| `FrameRate` | `30` | Positive finite numeric frames per second or an exact ratio such as `"30000/1001"`. |
| `FFmpegPath` | `"ffmpeg"` | Executable name or full path. |
| `FFmpegOptions` | shown below | Exact output argument vector placed after the raw input. |
| `FrameSize` | `[]` | Optional `[width height]`; empty means detect the first frame. |
| `Overwrite` | `false` | Permit replacement of an existing output file. Accepts logical values or numeric `0` and `1`. |

These settings are locked from `open` through `close`, including the lazy ready state. This catches accidental command changes before the first frame. Read-only status properties are `IsOpen`, `IsEncoding`, `FramesWritten`, `DurationWritten`, `Width`, and `Height`.

When `FrameSize` is nonempty, `open` starts FFmpeg immediately. Every later frame must match it. Otherwise the first frame sets `Width` and `Height`. A mismatch reports both expected and received dimensions.

Saving a writer to a MAT-file preserves its configuration. The loaded writer starts closed with fresh counters and no running process.

## Frames and color

`writeVideo` accepts either:

```matlab
writeVideo(writer, getframe(fig)); % scalar struct with .cdata
writeVideo(writer, rgb);           % H-by-W-by-3 uint8 array
```

No numeric scaling, color correction, or hidden color-space conversion occurs in MATLAB. Input is declared to FFmpeg as packed `rgb24`. Internally, `permute(rgb, [3 2 1])` converts MATLAB's column-major array layout to left-to-right, top-to-bottom `R G B R G B ...` bytes. Output conversion is controlled by FFmpeg options such as `-pix_fmt`, `-color_range`, `-colorspace`, `-color_primaries`, `-color_trc`, and `-vf`.

The default filter pads odd-sized frames with up to one white pixel at the right and bottom edges. `Width` and `Height` report the input size. For custom options with `-pix_fmt yuv420p` and no video filter, the writer checks that the input dimensions are even. If the first frame fails this check, you can retry with a compatible frame.

The default filter converts RGB to full-range BT.709 YUV and the encoder tags the stream accordingly. This keeps white backgrounds white in PowerPoint even if playback ignores the range tag. Keep the explicit `scale` conversion and the following `format=yuv420p` stage together when customizing the filter for slides.

## FFmpeg options and ordering

The default `FFmpegOptions` value is:

```matlab
["-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2:color=white," + ...
     "scale=out_color_matrix=bt709:out_range=pc,format=yuv420p," + ...
     "setparams=color_primaries=bt709:color_trc=bt709", ...
 "-c:v", "libx264", "-preset", "slow", "-crf", "12", ...
 "-profile:v", "high", "-pix_fmt", "yuv420p", ...
 "-colorspace", "bt709", "-color_primaries", "bt709", ...
 "-color_trc", "bt709", "-color_range", "pc", ...
 "-movflags", "+faststart"]
```

For archival encodes, `-preset veryslow` and `-crf 10` are available at the cost of more encoding time and potentially larger files from the lower CRF.

Assigning `FFmpegOptions` **replaces this vector completely**. The class does not silently reinsert defaults, so alternative codecs and advanced options do not receive conflicting arguments:

```matlab
writer.FFmpegOptions = [ ...
    "-c:v", "libx264", "-crf", "15", ...
    "-vf", "scale=1280:-2", ...
    "-colorspace", "bt709", ...
    "-color_primaries", "bt709", ...
    "-color_trc", "bt709"];
```

You can also modify the current vector conveniently:

```matlab
writer.setFFmpegOption("-crf", "18");
writer.setFFmpegOption("-an");
writer.addFFmpegOptions("-metadata", "title=MATLAB animation");
```

The generated ordering is:

```text
FFmpegPath
  internal process/input options
  -f rawvideo -pixel_format rgb24 -video_size WIDTHxHEIGHT
  -framerate FPS -i pipe:0
  FFmpegOptions
  file:ABSOLUTE_FILENAME
```

The writer reserves a new destination when encoding starts. FFmpeg can overwrite the file reserved by this writer or a destination explicitly allowed by `Overwrite=true`. The output token names a local file, and relative paths are resolved at `open` so later folder changes do not affect the destination. The raw input declaration is fixed. Each `FFmpegOptions` token is passed verbatim after `-i`. On Windows, embedded double quotes in a token, such as in a `drawtext` filter, can be interpreted differently during process launch. For complex filter text, use a separate text file where the filter supports one.

Inspect the exact token vector (including unresolved placeholders before the first frame) and a display-only shell-like rendering with:

```matlab
[arguments, commandText] = writer.getFFmpegCommand();
```

Use the rendered text for diagnostics. Pasting it into a shell can reinterpret characters in paths and options.

## Public methods

| Method | Purpose |
|---|---|
| `open(writer)` | Validate configuration, enter ready state, and start immediately only if `FrameSize` is known. |
| `writeVideo(writer, frame)` | Validate and synchronously stream one RGB frame. Pipe backpressure bounds memory use. |
| `close(writer)` | Flush and close stdin, wait for FFmpeg, check its exit code, and release resources. |
| `addFFmpegOptions(writer, ...)` | Append one or more argument tokens. |
| `setFFmpegOption(writer, key, value)` | Replace or append an option. Omit the value for flags. Video codec and video filter aliases are recognized. |
| `getFFmpegCommand(writer)` | Return argument tokens and optional readable rendering. |
| `FFmpegVideoWriter.isFFmpegAvailable(path)` | Check whether `ffmpeg -version` succeeds. The executable path is optional. |

## Process and error handling

FFmpeg runs as a direct child process created by Java `ProcessBuilder`; no command shell or intermediate video file is involved. MATLAB writes through a 1 MiB `BufferedOutputStream`. A write may block when the encoder falls behind, which provides bounded-memory backpressure.

FFmpeg receives `-loglevel warning -nostats -nostdin`. Its merged output goes to a temporary diagnostic file, which is deleted during cleanup. Errors include the last 32,768 characters of the log. `close` signals EOF, waits for FFmpeg in short intervals, and checks the exit code. Normal finalization has no timeout. If encoding fails, the writer gives FFmpeg a short grace period before forcing it to exit and removes the failed output if it reserved that file. An existing output opened with `Overwrite=true` may already have been modified by FFmpeg when an error is reported.

`close` on a lazy writer before the first frame creates no video. Repeated `close` calls are harmless. `open` checks that the destination folder exists and rejects existing outputs unless `Overwrite=true`.

## Examples and tests

Runnable scripts are in [`examples`](examples):

- `example_basic.m`
- `example_custom_ffmpeg_options.m`
- `example_configure_after_construction.m`
- `example_direct_rgb.m`
- `example_safe_cleanup.m`

Run the test suite from the project directory:

```matlab
results = runtests("tests");
assertSuccess(results);
```

Integration tests run when FFmpeg is available. The metadata checks use ffprobe. The default-encoding test checks the range and BT.709 tags, the exact frame rate, the padded dimensions, and the native luma samples. A grayscale conversion can expand video levels, so the test reads the luma plane directly with `extractplanes=y`.

## Limitations

- Only `uint8` H-by-W-by-3 RGB input is accepted.
- Audio and variable frame rate are not supported.
- A single writer has one fixed resolution per open/close session.
- `FFmpegOptions` are passed through rather than semantically validated; unsupported combinations are reported by FFmpeg at write or close.
- Graceful destructor cleanup cannot surface diagnostics. Explicit `close` is recommended.

## License

FFmpegVideoWriter is licensed under the GNU General Public License, version 3 only (`GPL-3.0-only`). See [LICENSE](LICENSE).
