% Direct H-by-W-by-3 uint8 frames; no figure or getframe is required.
% SPDX-License-Identifier: GPL-3.0-only

ffmpegPath = "ffmpeg"; % Use the full executable path if needed.
outputPath = string(tempname) + ".mp4";
writer = FFmpegVideoWriter(outputPath, "FFmpegPath", ffmpegPath, ...
    "FrameRate", 24, "FrameSize", [320 240]);
open(writer); % FrameSize is known, so FFmpeg starts here.
cleanupWriter = onCleanup(@() close(writer));

[x, y] = meshgrid(0:319, 0:239);
for k = 1:120
    rgb = uint8(cat(3, mod(x + 2*k, 256), ...
        mod(y + 3*k, 256), mod(x + y + k, 256)));
    writeVideo(writer, rgb);
end

close(writer);
clear cleanupWriter
fprintf('Wrote %s\n', outputPath);
