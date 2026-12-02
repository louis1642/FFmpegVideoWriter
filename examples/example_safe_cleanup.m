% SPDX-License-Identifier: GPL-3.0-only
% onCleanup finalizes complete frames if unrelated animation code errors.
writer = FFmpegVideoWriter("safe_cleanup.mp4", ...
    "FrameRate", 30, "Overwrite", true);
open(writer);
cleanupWriter = onCleanup(@() close(writer));

try
    for k = 1:100
        rgb = uint8(randi([0 255], 120, 160, 3));
        writeVideo(writer, rgb);
        % Other animation work that might throw can run here.
    end
    close(writer); % Explicit close is where FFmpeg diagnostics are reported.
    clear cleanupWriter
catch exception
    % cleanupWriter gracefully closes the pipe while this error propagates.
    rethrow(exception)
end
