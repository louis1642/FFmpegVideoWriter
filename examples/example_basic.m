% SPDX-License-Identifier: GPL-3.0-only
% Basic figure animation streamed directly to an H.264 MP4.
writer = FFmpegVideoWriter("sine_wave.mp4", "Overwrite", true);
writer.FrameRate = 60;
open(writer);
cleanupWriter = onCleanup(@() close(writer));

fig = figure('Color', 'white');
x = linspace(0, 2*pi, 1000);
for k = 1:300
    plot(x, sin(x + 2*pi*k/300), 'LineWidth', 2);
    ylim([-1.1 1.1]);
    xlabel('x');
    ylabel('sin(x + phase)');
    drawnow;
    writeVideo(writer, getframe(fig));
end

close(writer);
clear cleanupWriter
