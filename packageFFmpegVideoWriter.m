% SPDX-License-Identifier: GPL-3.0-only
function packageFFmpegVideoWriter(version)
%PACKAGEFFMPEGVIDEOWRITER Build the toolbox using MATLAB R2023a or later.

version = char(version);
if isempty(regexp(version, '^(0|[1-9][0-9]{0,4})(\.(0|[1-9][0-9]{0,4})){2}$', 'once'))
    error('FFmpegVideoWriter:InvalidToolboxVersion', ...
        'Use a numeric major.minor.patch version, such as 1.0.0.');
end

root = fileparts(mfilename('fullpath'));
outputFolder = fullfile(root, 'dist');
if ~isfolder(outputFolder)
    mkdir(outputFolder);
end

opts = matlab.addons.toolbox.ToolboxOptions(root, ...
    '2e5a6b1d-f170-4bc9-9923-b77a80db76d5');
opts.ToolboxName = 'FFmpegVideoWriter';
opts.ToolboxVersion = version;
opts.Summary = 'Stream RGB frames from MATLAB to an external FFmpeg encoder.';
opts.ToolboxImageFile = fullfile(root, 'assets', 'FFmpegVideoWriter-icon-4x3.png');
opts.ToolboxFiles = fullfile(root, {'FFmpegVideoWriter.m', 'README.md', 'LICENSE', 'examples'});
opts.ToolboxMatlabPath = {root};
opts.MinimumMatlabRelease = 'R2021a';
opts.SupportedPlatforms.MatlabOnline = false;
opts.OutputFile = fullfile(outputFolder, 'FFmpegVideoWriter.mltbx');
matlab.addons.toolbox.packageToolbox(opts);
end
