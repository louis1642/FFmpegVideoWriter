classdef FFmpegVideoWriter < handle
    %FFMPEGVIDEOWRITER Stream MATLAB RGB frames directly to FFmpeg.
    %   W = FFMPEGVIDEOWRITER(FILENAME) creates a writer for FILENAME. The
    %   writer sends uint8 RGB frames to FFmpeg through standard input; it
    %   never creates an intermediate AVI or image sequence.
    %
    %   W = FFMPEGVIDEOWRITER(FILENAME, NAME, VALUE, ...) also sets any of
    %   these properties: FrameRate, FFmpegPath, FFmpegOptions, FrameSize,
    %   and Overwrite.
    %
    %   OPEN(W) makes the writer ready. If FrameSize is empty (the default),
    %   FFmpeg starts lazily when WRITEVIDEO receives the first frame. That
    %   frame determines [width height]. If FrameSize is specified, OPEN
    %   starts FFmpeg immediately.
    %
    %   WRITEVIDEO(W, FRAME) accepts either a scalar getframe-style struct
    %   whose cdata field is an H-by-W-by-3 uint8 RGB array, or that RGB
    %   array directly. All frames must have identical dimensions.
    %
    %   CLOSE(W) closes FFmpeg's input, waits for encoding to finish, and
    %   checks its exit status. Repeated calls to CLOSE are harmless.
    %
    %   Public configurable properties (set them before OPEN):
    %     Filename       - Output filename (string scalar)
    %     FrameRate      - Numeric FPS or exact ratio such as "30000/1001"
    %     FFmpegPath     - FFmpeg executable/path (default "ffmpeg")
    %     FFmpegOptions  - Output arguments placed after -i pipe:0
    %     FrameSize      - Optional [width height], or [] for auto-detection
    %     Overwrite      - Replace an existing output (default false)
    %
    %   Public read-only properties:
    %     IsOpen, IsEncoding, FramesWritten, DurationWritten, Width, Height
    %
    %   Methods:
    %     open, writeVideo, close, addFFmpegOptions, setFFmpegOption,
    %     getFFmpegCommand, delete
    %
    %   Static method:
    %     isFFmpegAvailable
    %
    %   FFmpegOptions is the exact output argument list; assigning it
    %   replaces the defaults rather than merging with them. Internal raw
    %   input arguments are controlled by this class and precede -i.
    %   The default H.264 options pad odd sizes with white and convert RGB
    %   to full-range BT.709 YUV so white stays white in PowerPoint. Keep
    %   the scale and format stages together when changing the filter.
    %
    %   Requires MATLAB R2021a or later and a Java-enabled MATLAB. FFmpeg
    %   must be installed separately and available through FFmpegPath.
    %   Default H.264 MP4 encoding requires the libx264 encoder.
    %
    %   SPDX-License-Identifier: GPL-3.0-only

    properties (Dependent)
        %Filename Output video filename.
        Filename
        %FrameRate Positive numeric frame rate or exact rational string.
        FrameRate
        %FFmpegPath FFmpeg executable name or full path.
        FFmpegPath
        %FFmpegOptions String vector of output arguments after -i pipe:0.
        FFmpegOptions
        %FrameSize Optional [width height]; [] detects it from the first frame.
        FrameSize
        %Overwrite Whether an existing output file may be replaced.
        Overwrite
    end

    properties (SetAccess = private, Transient)
        %IsOpen True after open and before close.
        IsOpen = false
        %IsEncoding True while an FFmpeg process is active.
        IsEncoding = false
        %FramesWritten Number of complete frames written to FFmpeg stdin.
        FramesWritten = 0
        %Width Active/detected frame width, or [] before it is known.
        Width = []
        %Height Active/detected frame height, or [] before it is known.
        Height = []
    end

    properties (Dependent, SetAccess = private)
        %DurationWritten Duration represented by FramesWritten, in seconds.
        DurationWritten
    end

    properties (Access = private)
        Filename_ string = ""
        FrameRate_ = 30
        FFmpegPath_ string = "ffmpeg"
        FFmpegOptions_ string = [ ...
            "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2:color=white," + ...
                "scale=out_color_matrix=bt709:out_range=pc,format=yuv420p," + ...
                "setparams=color_primaries=bt709:color_trc=bt709", ...
            "-c:v", "libx264", "-preset", "slow", "-crf", "12", ...
            "-profile:v", "high", "-pix_fmt", "yuv420p", ...
            "-colorspace", "bt709", "-color_primaries", "bt709", ...
            "-color_trc", "bt709", "-color_range", "pc", ...
            "-movflags", "+faststart"]
        FrameSize_ double = []
        Overwrite_ logical = false
    end

    properties (Access = private, Transient)
        State string = "closed"
        Process = []
        InputStream = []
        DiagnosticFile string = ""
        OutputPath string = ""
        ExecutablePath string = ""
        OutputExistedAtOpen logical = false
        ReservedOutput logical = false
    end

    methods
        function obj = FFmpegVideoWriter(filename, varargin)
            %FFMPEGVIDEOWRITER Construct a streaming video writer.
            if nargin < 1
                error('FFmpegVideoWriter:MissingFilename', ...
                    'An output filename is required.');
            end
            obj.Filename = filename;

            if mod(numel(varargin), 2) ~= 0
                error('FFmpegVideoWriter:InvalidNameValue', ...
                    'Constructor options must be name-value pairs.');
            end
            publicNames = ["Filename", "FrameRate", "FFmpegPath", ...
                "FFmpegOptions", "FrameSize", "Overwrite"];
            for k = 1:2:numel(varargin)
                name = string(varargin{k});
                if ~isscalar(name) || ismissing(name)
                    error('FFmpegVideoWriter:InvalidNameValue', ...
                        'Property names must be nonmissing text scalars.');
                end
                index = find(strcmpi(name, publicNames), 1);
                if isempty(index)
                    error('FFmpegVideoWriter:UnknownProperty', ...
                        'Unknown constructor property "%s".', name);
                end
                obj.(char(publicNames(index))) = varargin{k + 1};
            end
        end

        function value = get.Filename(obj)
            value = obj.Filename_;
        end

        function set.Filename(obj, value)
            obj.assertConfigurable('Filename');
            value = FFmpegVideoWriter.textScalar(value, 'Filename');
            if strlength(value) == 0
                error('FFmpegVideoWriter:InvalidFilename', ...
                    'Filename must not be empty.');
            end
            obj.Filename_ = value;
        end

        function value = get.FrameRate(obj)
            value = obj.FrameRate_;
        end

        function set.FrameRate(obj, value)
            obj.assertConfigurable('FrameRate');
            if isnumeric(value) && isreal(value) && isscalar(value) && ...
                    isfinite(value) && value > 0
                obj.FrameRate_ = double(value);
                return
            end
            if (isstring(value) && isscalar(value) && ~ismissing(value)) || ...
                    (ischar(value) && isrow(value))
                token = regexp(char(value), '^[0-9]+/[0-9]+$', 'match', 'once');
                if strcmp(token, char(value)) && ~isempty(token)
                    terms = str2double(split(string(value), "/"));
                    if all(terms > 0 & terms <= double(intmax('int32')))
                        obj.FrameRate_ = string(value);
                        return
                    end
                end
            end
            error('FFmpegVideoWriter:InvalidFrameRate', ...
                ['FrameRate must be a positive finite numeric scalar or a ' ...
                 'ratio of positive 32-bit integers such as "30000/1001".']);
        end

        function value = get.FFmpegPath(obj)
            value = obj.FFmpegPath_;
        end

        function set.FFmpegPath(obj, value)
            obj.assertConfigurable('FFmpegPath');
            value = FFmpegVideoWriter.textScalar(value, 'FFmpegPath');
            if strlength(value) == 0
                error('FFmpegVideoWriter:InvalidFFmpegPath', ...
                    'FFmpegPath must not be empty.');
            end
            obj.FFmpegPath_ = value;
        end

        function value = get.FFmpegOptions(obj)
            value = obj.FFmpegOptions_;
        end

        function set.FFmpegOptions(obj, value)
            obj.assertConfigurable('FFmpegOptions');
            obj.FFmpegOptions_ = FFmpegVideoWriter.argumentVector( ...
                value, 'FFmpegOptions');
        end

        function value = get.FrameSize(obj)
            value = obj.FrameSize_;
        end

        function set.FrameSize(obj, value)
            obj.assertConfigurable('FrameSize');
            if isempty(value)
                obj.FrameSize_ = [];
                return
            end
            if ~(isnumeric(value) && isreal(value) && numel(value) == 2 && ...
                    all(isfinite(value(:))) && all(value(:) > 0) && ...
                    all(value(:) == fix(value(:))))
                error('FFmpegVideoWriter:InvalidFrameSize', ...
                    'FrameSize must be [] or a positive integer [width height] vector.');
            end
            obj.FrameSize_ = double(reshape(value, 1, 2));
        end

        function value = get.Overwrite(obj)
            value = obj.Overwrite_;
        end

        function set.Overwrite(obj, value)
            obj.assertConfigurable('Overwrite');
            if ~(isscalar(value) && (islogical(value) || ...
                    (isnumeric(value) && isreal(value) && (value == 0 || value == 1))))
                error('FFmpegVideoWriter:InvalidOverwrite', ...
                    'Overwrite must be a logical scalar or numeric 0 or 1.');
            end
            obj.Overwrite_ = logical(value);
        end

        function value = get.DurationWritten(obj)
            rate = obj.FrameRate_;
            if isstring(rate)
                terms = str2double(split(rate, "/"));
                rate = terms(1) / terms(2);
            end
            value = double(obj.FramesWritten) / rate;
        end

        function open(obj)
            %OPEN Prepare the writer and optionally start FFmpeg.
            if obj.State ~= "closed"
                error('FFmpegVideoWriter:AlreadyOpen', ...
                    'The writer is already open. Call close before opening it again.');
            end
            outputPath = FFmpegVideoWriter.absolutePath(obj.Filename_);
            if ~isfolder(fileparts(outputPath))
                error('FFmpegVideoWriter:OutputFolderMissing', ...
                    'Output folder does not exist: %s', fileparts(outputPath));
            end
            outputExists = isfile(outputPath);
            if outputExists && ~obj.Overwrite_
                error('FFmpegVideoWriter:OutputExists', ...
                    ['Output file already exists: %s\nSet Overwrite to true ' ...
                     'to replace it.'], obj.Filename_);
            end
            executablePath = FFmpegVideoWriter.resolveExecutable(obj.FFmpegPath_);
            if ~FFmpegVideoWriter.isFFmpegAvailable(executablePath)
                error('FFmpegVideoWriter:FFmpegUnavailable', ...
                    ['FFmpeg executable could not be found or started. ' ...
                     'Set writer.FFmpegPath to the full path of your FFmpeg executable.']);
            end

            obj.FramesWritten = 0;
            obj.Width = [];
            obj.Height = [];
            obj.IsOpen = true;
            obj.IsEncoding = false;
            obj.State = "ready";
            obj.OutputPath = outputPath;
            obj.ExecutablePath = executablePath;
            obj.OutputExistedAtOpen = outputExists;

            if ~isempty(obj.FrameSize_)
                obj.Width = obj.FrameSize_(1);
                obj.Height = obj.FrameSize_(2);
                try
                    obj.validatePixelFormatDimensions(obj.Width, obj.Height);
                    obj.startProcess();
                catch exception
                    obj.abortEncoding();
                    rethrow(exception)
                end
            end
        end

        function writeVideo(obj, frame)
            %WRITEVIDEO Stream one uint8 RGB frame to FFmpeg.
            if obj.State == "closed"
                error('FFmpegVideoWriter:NotOpen', ...
                    'Call open(writer) before writeVideo(writer, frame).');
            end
            if ~(obj.State == "ready" || obj.State == "encoding")
                error('FFmpegVideoWriter:InvalidState', ...
                    'Frames cannot be written while the writer is in state "%s".', obj.State);
            end

            rgb = obj.extractRGB(frame);
            [height, width, ~] = size(rgb);
            if isempty(obj.Width)
                obj.validatePixelFormatDimensions(width, height);
                obj.Width = width;
                obj.Height = height;
                try
                    obj.startProcess();
                catch exception
                    obj.abortEncoding();
                    rethrow(exception)
                end
            elseif width ~= obj.Width || height ~= obj.Height
                error('FFmpegVideoWriter:FrameSizeMismatch', ...
                    ['Frame dimensions do not match. Expected %d-by-%d pixels ' ...
                     '(width-by-height), but received %d-by-%d.'], ...
                    obj.Width, obj.Height, width, height);
            end

            % MATLAB is column-major. This permutation makes the linear byte
            % sequence R,G,B from left to right and then top to bottom.
            bytes = permute(rgb, [3 2 1]);
            bytes = bytes(:);
            signedBytes = typecast(bytes, 'int8');
            try
                obj.InputStream.write(signedBytes, 0, numel(signedBytes));
                obj.FramesWritten = obj.FramesWritten + 1;
            catch exception
                diagnostic = obj.abortEncoding();
                error('FFmpegVideoWriter:WriteFailed', ...
                    'Failed while streaming a frame to FFmpeg.%s\nCause: %s', ...
                    FFmpegVideoWriter.formatDiagnostic(diagnostic), exception.message);
            end
        end

        function close(obj)
            %CLOSE Finalize the video and wait for FFmpeg to exit.
            if obj.State == "closed" || obj.State == "closing"
                return
            end
            if obj.State == "ready"
                obj.resetClosedState();
                return
            end

            obj.State = "closing";
            cleanup = onCleanup(@() obj.abortIfClosing());
            streamError = [];
            try
                if ~isempty(obj.InputStream)
                    obj.InputStream.close();
                end
            catch exception
                streamError = exception;
            end
            obj.InputStream = [];

            try
                exitCode = FFmpegVideoWriter.waitForProcess(obj.Process, inf);
            catch exception
                diagnostic = obj.abortEncoding();
                error('FFmpegVideoWriter:WaitFailed', ...
                    'Could not wait for FFmpeg to finish.%s\nCause: %s', ...
                    FFmpegVideoWriter.formatDiagnostic(diagnostic), exception.message);
            end
            if ~isempty(streamError) || exitCode ~= 0
                diagnostic = obj.abortEncoding();
                if isempty(streamError)
                    cause = "";
                else
                    cause = newline + "Cause: " + string(streamError.message);
                end
                error('FFmpegVideoWriter:FFmpegFailed', ...
                    'FFmpeg failed with exit code %d.%s%s', exitCode, ...
                    FFmpegVideoWriter.formatDiagnostic(diagnostic), cause);
            end
            obj.cleanupProcess();
            obj.resetClosedState();
            clear cleanup
        end

        function addFFmpegOptions(obj, varargin)
            %ADDFFMPEGOPTIONS Append arbitrary output arguments.
            %   W.addFFmpegOptions("-crf", "15") appends both tokens. Use
            %   setFFmpegOption to replace an existing option.
            obj.assertConfigurable('FFmpegOptions');
            additions = FFmpegVideoWriter.vararginArguments(varargin);
            obj.FFmpegOptions_ = [obj.FFmpegOptions_, additions];
        end

        function setFFmpegOption(obj, option, value)
            %SETFFMPEGOPTION Set or append an option with or without a value.
            %   Use W.setFFmpegOption("-an") for a flag. Pass VALUE for
            %   options that take an argument. Video codec and video filter
            %   aliases are treated as the same option.
            obj.assertConfigurable('FFmpegOptions');
            option = FFmpegVideoWriter.textScalar(option, 'option');
            replacement = option;
            if nargin == 3
                replacement = [option, FFmpegVideoWriter.textScalar(value, 'value')];
            end
            if any(strlength(replacement) == 0)
                error('FFmpegVideoWriter:InvalidFFmpegOption', ...
                    'Option and value must not be empty.');
            end
            aliases = option;
            switch option
                case {"-c:v", "-vcodec", "-codec:v"}
                    aliases = ["-c:v", "-vcodec", "-codec:v"];
                case {"-vf", "-filter:v"}
                    aliases = ["-vf", "-filter:v"];
            end
            options = obj.FFmpegOptions_;
            indices = find(ismember(options, aliases));
            if isempty(indices)
                obj.FFmpegOptions_ = [options, replacement];
                return
            end
            removed = indices;
            if nargin == 3
                removed = [indices, indices(indices < numel(options)) + 1];
            end
            options(unique(removed)) = [];
            first = indices(1);
            obj.FFmpegOptions_ = [options(1:first-1), replacement, options(first:end)];
        end

        function [commandArguments, displayCommand] = getFFmpegCommand(obj)
            %GETFFMPEGCOMMAND Return argument tokens and a display-only command.
            %   ARGS = W.getFFmpegCommand() returns a string vector, including
            %   the executable. Unknown dimensions appear as <WIDTH>x<HEIGHT>.
            %   [ARGS, TEXT] also returns a diagnostic string for display.
            %   Do not paste TEXT into a shell.
            if isempty(obj.Width)
                if isempty(obj.FrameSize_)
                    width = "<WIDTH>";
                    height = "<HEIGHT>";
                else
                    width = string(obj.FrameSize_(1));
                    height = string(obj.FrameSize_(2));
                end
            else
                width = string(obj.Width);
                height = string(obj.Height);
            end
            commandArguments = obj.buildCommand(width, height);
            if nargout > 1
                quoted = arrayfun(@FFmpegVideoWriter.quoteForDisplay, commandArguments);
                displayCommand = strjoin(quoted, " ");
            end
        end

        function delete(obj)
            %DELETE Gracefully finalize an active writer without throwing.
            %   Clearing an open writer closes stdin and lets FFmpeg finalize
            %   any complete frames. Errors are intentionally suppressed in a
            %   destructor; call close explicitly when diagnostics matter.
            if obj.State == "closed"
                return
            end
            try
                close(obj);
            catch
                obj.abortEncoding();
            end
        end
    end

    methods (Static)
        function available = isFFmpegAvailable(ffmpegPath)
            %ISFFMPEGAVAILABLE True if the selected FFmpeg can be started.
            %   TF = FFMPEGVIDEOWRITER.ISFFMPEGAVAILABLE() checks "ffmpeg".
            %   TF = FFMPEGVIDEOWRITER.ISFFMPEGAVAILABLE(PATH) checks PATH.
            %   The check runs ffmpeg -version. Encoder support must be
            %   checked separately for the selected FFmpegOptions.
            if nargin < 1
                ffmpegPath = "ffmpeg";
            end
            try
                ffmpegPath = FFmpegVideoWriter.textScalar(ffmpegPath, 'FFmpegPath');
                ffmpegPath = FFmpegVideoWriter.resolveExecutable(ffmpegPath);
                available = false;
                if strlength(ffmpegPath) == 0
                    return
                end
                logFile = string(tempname) + ".log";
                logCleanup = onCleanup(@() FFmpegVideoWriter.deleteFileIfPresent(logFile));
                builder = FFmpegVideoWriter.makeProcessBuilder([ffmpegPath, "-version"]);
                builder.redirectErrorStream(true);
                builder.redirectOutput(java.io.File(char(logFile)));
                process = builder.start();
                processCleanup = onCleanup(@() FFmpegVideoWriter.terminateProcess(process));
                available = FFmpegVideoWriter.waitForProcess(process, 10) == 0;
                clear processCleanup logCleanup
            catch
                available = false;
            end
        end
    end

    methods (Access = private)
        function assertConfigurable(obj, propertyName)
            if obj.State ~= "closed"
                error('FFmpegVideoWriter:ConfigurationLocked', ...
                    ['%s cannot be changed after open. Call close before ' ...
                     'changing encoding configuration.'], propertyName);
            end
        end

        function startProcess(obj)
            if ~obj.OutputExistedAtOpen
                % Claim a new destination atomically so a failed writer can
                % clean up without removing a competing writer's output.
                outputFile = java.io.File(char(obj.OutputPath));
                obj.ReservedOutput = outputFile.createNewFile();
                if ~obj.ReservedOutput && ~obj.Overwrite_
                    error('FFmpegVideoWriter:OutputExists', ...
                        'Output file already exists: %s', obj.OutputPath);
                end
            end
            commandArguments = obj.buildCommand(string(obj.Width), string(obj.Height));
            obj.DiagnosticFile = string(tempname) + ".log";
            try
                builder = FFmpegVideoWriter.makeProcessBuilder(commandArguments);
                builder.redirectErrorStream(true);
                builder.redirectOutput(java.io.File(char(obj.DiagnosticFile)));
                obj.Process = builder.start();
                rawStream = obj.Process.getOutputStream();
                obj.InputStream = java.io.BufferedOutputStream(rawStream, 1024 * 1024);
                obj.State = "encoding";
                obj.IsEncoding = true;
            catch exception
                diagnostic = obj.abortEncoding();
                error('FFmpegVideoWriter:FFmpegStartFailed', ...
                    ['FFmpeg executable could not be found or started. Set ' ...
                     'writer.FFmpegPath to the full executable path.%s\nCause: %s'], ...
                    FFmpegVideoWriter.formatDiagnostic(diagnostic), exception.message);
            end
        end

        function commandArguments = buildCommand(obj, width, height)
            if obj.Overwrite_ || obj.ReservedOutput
                overwriteArgument = "-y";
            else
                overwriteArgument = "-n";
            end
            executable = obj.ExecutablePath;
            outputPath = obj.OutputPath;
            if obj.State == "closed"
                executable = obj.FFmpegPath_;
                outputPath = FFmpegVideoWriter.absolutePath(obj.Filename_);
            end
            rate = obj.FrameRate_;
            if isnumeric(rate)
                rate = FFmpegVideoWriter.numberText(rate);
            end
            commandArguments = [executable, "-hide_banner", "-loglevel", ...
                "warning", "-nostats", "-nostdin", overwriteArgument, ...
                "-f", "rawvideo", "-pixel_format", "rgb24", ...
                "-video_size", width + "x" + height, ...
                "-framerate", rate, ...
                "-i", "pipe:0", obj.FFmpegOptions_, "file:" + outputPath];
        end

        function rgb = extractRGB(~, frame)
            if isstruct(frame)
                if ~isscalar(frame) || ~isfield(frame, 'cdata')
                    error('FFmpegVideoWriter:InvalidFrame', ...
                        'A frame struct must be scalar and contain a cdata field.');
                end
                rgb = frame.cdata;
            else
                rgb = frame;
            end
            if ~(isa(rgb, 'uint8') && isreal(rgb) && ~isempty(rgb) && ndims(rgb) == 3 && ...
                    size(rgb, 3) == 3)
                error('FFmpegVideoWriter:InvalidFrame', ...
                    'Frame data must be an H-by-W-by-3 uint8 RGB array.');
            end
        end

        function validatePixelFormatDimensions(obj, width, height)
            options = obj.FFmpegOptions_;
            pixelFormat = "";
            for k = 1:numel(options)-1
                if options(k) == "-pix_fmt" || options(k) == "-pixel_format"
                    pixelFormat = lower(options(k + 1));
                end
            end
            hasFilter = any(options == "-vf") || any(options == "-filter:v") || ...
                any(options == "-filter_complex");
            if pixelFormat == "yuv420p" && ~hasFilter && ...
                    (mod(width, 2) ~= 0 || mod(height, 2) ~= 0)
                error('FFmpegVideoWriter:IncompatibleFrameSize', ...
                    ['The yuv420p output pixel format requires even dimensions; ' ...
                     'received %d-by-%d. Use even dimensions, select another ' ...
                     'pixel format, or provide an FFmpeg video filter that ' ...
                     'produces compatible dimensions.'], width, height);
            end
        end

        function diagnostic = readDiagnostic(obj)
            diagnostic = "";
            if strlength(obj.DiagnosticFile) == 0 || ~isfile(obj.DiagnosticFile)
                return
            end
            try
                diagnostic = string(fileread(obj.DiagnosticFile));
                maxCharacters = 32768;
                if strlength(diagnostic) > maxCharacters
                    diagnostic = "..." + extractAfter(diagnostic, ...
                        strlength(diagnostic) - maxCharacters);
                end
                diagnostic = strtrim(diagnostic);
            catch
                diagnostic = "";
            end
        end

        function cleanupProcess(obj)
            if ~isempty(obj.InputStream)
                try
                    obj.InputStream.close();
                catch
                end
            end
            obj.InputStream = [];
            obj.Process = [];
            if strlength(obj.DiagnosticFile) > 0
                FFmpegVideoWriter.deleteFileIfPresent(obj.DiagnosticFile);
            end
            obj.DiagnosticFile = "";
        end

        function diagnostic = abortEncoding(obj)
            FFmpegVideoWriter.terminateProcess(obj.Process);
            diagnostic = obj.readDiagnostic();
            obj.cleanupProcess();
            if obj.ReservedOutput
                FFmpegVideoWriter.deleteFileIfPresent(obj.OutputPath);
            end
            obj.resetClosedState();
        end

        function abortIfClosing(obj)
            if obj.State == "closing"
                obj.abortEncoding();
            end
        end

        function resetClosedState(obj)
            obj.State = "closed";
            obj.IsOpen = false;
            obj.IsEncoding = false;
            obj.OutputPath = "";
            obj.ExecutablePath = "";
            obj.OutputExistedAtOpen = false;
            obj.ReservedOutput = false;
        end
    end

    methods (Static, Access = private)
        function path = absolutePath(path)
            file = java.io.File(char(path));
            if ~file.isAbsolute()
                file = java.io.File(pwd, char(path));
            end
            path = string(file.getPath());
        end

        function executable = resolveExecutable(name)
            executable = "";
            if strlength(name) == 0
                return
            end
            if ispc
                [~, ~, extension] = fileparts(name);
                if strlength(extension) == 0
                    name = name + ".exe";
                end
            end
            if contains(name, "/") || (ispc && any(contains(name, ["\", ":"])))
                executable = FFmpegVideoWriter.absolutePath(name);
                return
            end

            folders = split(string(getenv('PATH')), pathsep);
            for folder = reshape(folders, 1, [])
                if strlength(folder) == 0
                    continue
                end
                if ispc
                    folder = erase(folder, '"');
                    entry = java.io.File(char(folder));
                    if ~entry.isAbsolute()
                        continue
                    end
                end
                candidate = FFmpegVideoWriter.absolutePath(fullfile(folder, name));
                file = java.io.File(char(candidate));
                if file.isFile() && file.canExecute()
                    executable = candidate;
                    return
                end
            end
        end

        function exitCode = waitForProcess(process, timeoutSeconds)
            unit = java.util.concurrent.TimeUnit.MILLISECONDS;
            started = tic;
            while ~process.waitFor(int64(200), unit)
                drawnow limitrate nocallbacks
                if toc(started) >= timeoutSeconds
                    error('FFmpegVideoWriter:Timeout', ...
                        'FFmpeg did not exit within %g seconds.', timeoutSeconds);
                end
            end
            exitCode = process.exitValue();
        end

        function terminateProcess(process)
            if isempty(process) || ~process.isAlive()
                return
            end
            unit = java.util.concurrent.TimeUnit.MILLISECONDS;
            try
                process.destroy();
                if process.waitFor(int64(2000), unit)
                    return
                end
            catch
            end
            try
                process.destroyForcibly();
                process.waitFor(int64(2000), unit);
            catch
            end
        end

        function value = textScalar(value, name)
            isCharacterVector = ischar(value) && (isrow(value) || isempty(value));
            if ~(isCharacterVector || (isstring(value) && isscalar(value)))
                error('FFmpegVideoWriter:InvalidText', ...
                    '%s must be a character vector or string scalar.', name);
            end
            value = string(value);
            if ismissing(value)
                error('FFmpegVideoWriter:InvalidText', ...
                    '%s must not be missing.', name);
            end
        end

        function values = argumentVector(value, name)
            if isempty(value)
                values = strings(1, 0);
            elseif ischar(value) && isrow(value)
                values = string({value});
            elseif isstring(value)
                values = reshape(value, 1, []);
            elseif iscellstr(value)
                values = reshape(string(value), 1, []);
            else
                error('FFmpegVideoWriter:InvalidArguments', ...
                    '%s must be a string vector, character vector, or cell array of character vectors.', name);
            end
            if any(ismissing(values)) || any(strlength(values) == 0)
                error('FFmpegVideoWriter:InvalidArguments', ...
                    '%s must not contain missing or empty arguments.', name);
            end
        end

        function values = vararginArguments(inputArguments)
            if isempty(inputArguments)
                values = strings(1, 0);
                return
            end
            if isscalar(inputArguments)
                values = FFmpegVideoWriter.argumentVector(inputArguments{1}, 'FFmpeg options');
                return
            end
            values = strings(1, numel(inputArguments));
            for k = 1:numel(inputArguments)
                values(k) = FFmpegVideoWriter.textScalar(inputArguments{k}, 'FFmpeg option');
            end
            if any(strlength(values) == 0)
                error('FFmpegVideoWriter:InvalidArguments', ...
                    'FFmpeg options must not be empty.');
            end
        end

        function builder = makeProcessBuilder(commandArguments)
            command = javaArray('java.lang.String', numel(commandArguments));
            for k = 1:numel(commandArguments)
                command(k) = java.lang.String(char(commandArguments(k)));
            end
            builder = java.lang.ProcessBuilder(command);
            if isunix && ~ismac
                environment = builder.environment();
                environment.remove('LD_LIBRARY_PATH');
            end
        end

        function text = numberText(value)
            text = string(sprintf('%.15g', value));
        end

        function text = quoteForDisplay(argument)
            argument = string(argument);
            doubleQuote = string(char(34));
            escapedQuote = string([char(92), char(34)]);
            needsQuotes = contains(argument, " ") || ...
                contains(argument, string(char(9))) || ...
                contains(argument, doubleQuote) || contains(argument, "'");
            if needsQuotes
                text = doubleQuote + replace(argument, doubleQuote, escapedQuote) + doubleQuote;
            else
                text = argument;
            end
        end

        function text = formatDiagnostic(diagnostic)
            if strlength(diagnostic) == 0
                text = "";
            else
                text = newline + "FFmpeg diagnostic:" + newline + diagnostic;
            end
        end

        function deleteFileIfPresent(filename)
            try
                if isfile(filename)
                    delete(filename);
                end
            catch
            end
        end
    end
end
