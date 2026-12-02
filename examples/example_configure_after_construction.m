% SPDX-License-Identifier: GPL-3.0-only
% All command-affecting properties can be set after construction, before open.
writer = FFmpegVideoWriter("configured_later.mp4");
writer.FrameRate = 30;
writer.FFmpegPath = "ffmpeg"; % A full path is also accepted.
writer.Overwrite = true;
writer.FFmpegOptions = ["-c:v", "libx264", "-crf", "18", ...
    "-pix_fmt", "yuv420p", "-movflags", "+faststart"];

open(writer);
for k = 1:60
    rgb = zeros(120, 160, 3, 'uint8');
    rgb(:, :, 1) = uint8(mod(4*k, 256));
    rgb(:, :, 2) = repmat(uint8(0:159), 120, 1);
    writeVideo(writer, rgb);
end
close(writer);
