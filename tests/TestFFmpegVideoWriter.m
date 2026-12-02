% SPDX-License-Identifier: GPL-3.0-only
classdef TestFFmpegVideoWriter < matlab.unittest.TestCase
    properties
        ProjectRoot
        TestRoot
        FFmpegAvailable
        FFprobeAvailable
    end

    methods (TestClassSetup)
        function addProjectToPath(testCase)
            testFile = mfilename('fullpath');
            testCase.ProjectRoot = fileparts(fileparts(testFile));
            addpath(testCase.ProjectRoot);
            testCase.addTeardown(@() rmpath(testCase.ProjectRoot));
            testCase.FFmpegAvailable = FFmpegVideoWriter.isFFmpegAvailable();
            [status, ~] = TestFFmpegVideoWriter.runFFmpegCommand('ffprobe -version');
            testCase.FFprobeAvailable = status == 0;
        end
    end

    methods (TestMethodSetup)
        function makeTemporaryDirectory(testCase)
            testCase.TestRoot = string(tempname) + " FFmpegVideoWriter tests";
            mkdir(testCase.TestRoot);
            testCase.addTeardown(@() TestFFmpegVideoWriter.removeTree(testCase.TestRoot));
        end
    end

    methods (Test)
        function constructionAndProperties(testCase)
            options = ["-c:v", "ffv1", "-pix_fmt", "rgb24"];
            writer = FFmpegVideoWriter("movie.mkv", ...
                "FrameRate", 48, "FFmpegPath", "ffmpeg", ...
                "FFmpegOptions", options, "FrameSize", [12 8], ...
                "Overwrite", true);

            testCase.verifyEqual(writer.Filename, "movie.mkv");
            testCase.verifyEqual(writer.FrameRate, 48);
            testCase.verifyEqual(writer.FFmpegPath, "ffmpeg");
            testCase.verifyEqual(writer.FFmpegOptions, options);
            testCase.verifyEqual(writer.FrameSize, [12 8]);
            testCase.verifyTrue(writer.Overwrite);
            testCase.verifyFalse(writer.IsOpen);
            testCase.verifyFalse(writer.IsEncoding);
            testCase.verifyEqual(writer.FramesWritten, 0);
        end

        function optionConvenienceMethodsAndCommand(testCase)
            filename = fullfile(pwd, "a path", "movie.mp4");
            writer = FFmpegVideoWriter(filename);
            writer.setFFmpegOption("-crf", "17");
            writer.setFFmpegOption("-vcodec", "libx264");
            writer.addFFmpegOptions("-an", "-sn", "-an");
            writer.setFFmpegOption("-an");
            writer.addFFmpegOptions("-metadata", "title=Pipe test");
            [tokens, displayText] = writer.getFFmpegCommand();

            crfIndex = find(tokens == "-crf", 1);
            testCase.verifyEqual(tokens(crfIndex + 1), "17");
            testCase.verifyEqual(sum(tokens == "-crf"), 1);
            testCase.verifyFalse(any(tokens == "-c:v"));
            testCase.verifyTrue(any(tokens == "-vcodec"));
            testCase.verifyEqual(sum(tokens == "-an"), 1);
            testCase.verifyTrue(any(tokens == "-sn"));
            testCase.verifyEqual(tokens(end), "file:" + filename);
            testCase.verifyTrue(any(tokens == "<WIDTH>x<HEIGHT>"));
            testCase.verifySubstring(displayText, '"' + tokens(end) + '"');
        end

        function configurationLocksAtOpen(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "lock.mp4");
            writer = TestFFmpegVideoWriter.newFastWriter(output);
            open(writer);
            cleanup = onCleanup(@() close(writer));
            testCase.verifyError(@() TestFFmpegVideoWriter.setFrameRate(writer, 20), ...
                'FFmpegVideoWriter:ConfigurationLocked');
            clear cleanup
            close(writer);
        end

        function writeBeforeOpenFails(testCase)
            writer = FFmpegVideoWriter("unused.mp4");
            testCase.verifyError(@() writeVideo(writer, zeros(4, 4, 3, 'uint8')), ...
                'FFmpegVideoWriter:NotOpen');
        end

        function openCloseWithoutFramesIsHarmless(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "empty.mp4");
            writer = TestFFmpegVideoWriter.newFastWriter(output);
            open(writer);
            testCase.verifyTrue(writer.IsOpen);
            testCase.verifyFalse(writer.IsEncoding);
            close(writer);
            close(writer);
            testCase.verifyFalse(writer.IsOpen);
            testCase.verifyFalse(isfile(output));
        end

        function frameSizeStartsImmediately(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "known_size.mp4");
            writer = TestFFmpegVideoWriter.newFastWriter(output);
            writer.FrameSize = [10 8];
            open(writer);
            cleanup = onCleanup(@() close(writer));
            testCase.verifyTrue(writer.IsEncoding);
            writeVideo(writer, zeros(8, 10, 3, 'uint8'));
            close(writer);
            clear cleanup
            testCase.verifyTrue(isfile(output));
        end

        function writesVideoAndDetectsSizeAndCount(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "detected.mp4");
            writer = TestFFmpegVideoWriter.newFastWriter(output);
            writer.FrameRate = 10;
            open(writer);
            cleanup = onCleanup(@() close(writer));
            for k = 1:3
                rgb = zeros(8, 12, 3, 'uint8');
                rgb(:, :, k) = 40 * k;
                writeVideo(writer, rgb);
            end
            testCase.verifyEqual(writer.Width, 12);
            testCase.verifyEqual(writer.Height, 8);
            testCase.verifyEqual(writer.FramesWritten, 3);
            testCase.verifyEqual(writer.DurationWritten, 0.3, 'AbsTol', eps);
            close(writer);
            clear cleanup
            testCase.verifyGreaterThan(dir(output).bytes, 0);

            if testCase.FFprobeAvailable
                metadata = TestFFmpegVideoWriter.probe(output, ...
                    'stream=width,height,r_frame_rate,nb_read_frames', true);
                testCase.verifySubstring(metadata, "width=12");
                testCase.verifySubstring(metadata, "height=8");
                testCase.verifySubstring(metadata, "r_frame_rate=10/1");
                testCase.verifySubstring(metadata, "nb_read_frames=3");
            end
        end

        function inconsistentDimensionsFail(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "mismatch.mp4");
            writer = TestFFmpegVideoWriter.newFastWriter(output);
            open(writer);
            cleanup = onCleanup(@() close(writer));
            writeVideo(writer, zeros(8, 10, 3, 'uint8'));
            testCase.verifyError(@() writeVideo(writer, zeros(8, 12, 3, 'uint8')), ...
                'FFmpegVideoWriter:FrameSizeMismatch');
            close(writer);
            clear cleanup
        end

        function validatesYUV420DimensionsButDefersFilters(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "odd.mp4");
            writer = TestFFmpegVideoWriter.newFastWriter(output);
            open(writer);
            testCase.verifyError(@() writeVideo(writer, zeros(7, 9, 3, 'uint8')), ...
                'FFmpegVideoWriter:IncompatibleFrameSize');
            testCase.verifyEmpty(writer.Width);
            writeVideo(writer, zeros(8, 10, 3, 'uint8'));
            close(writer);
            testCase.verifyTrue(isfile(output));

            filteredOutput = fullfile(testCase.TestRoot, "odd_filtered.mp4");
            writer = TestFFmpegVideoWriter.newFastWriter(filteredOutput);
            writer.addFFmpegOptions("-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2");
            open(writer);
            cleanup = onCleanup(@() close(writer));
            writeVideo(writer, zeros(7, 9, 3, 'uint8'));
            close(writer);
            clear cleanup
            testCase.verifyTrue(isfile(filteredOutput));
        end

        function defaultVideoPreservesFullRangeAndPadsOddFrames(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable && testCase.FFprobeAvailable);
            output = fullfile(testCase.TestRoot, "default.mp4");
            writer = FFmpegVideoWriter(output, "FrameRate", "30000/1001");
            rgb = 255 * ones(17, 31, 3, 'uint8');
            rgb(:, 17:end, 2:3) = 0;
            open(writer);
            writeVideo(writer, rgb);
            close(writer);
            testCase.verifyEqual([writer.Width, writer.Height], [31 17]);
            testCase.verifyEqual(writer.DurationWritten, 1001/30000, 'AbsTol', eps);

            metadata = TestFFmpegVideoWriter.probe(output, ...
                'stream=width,height,r_frame_rate,color_range,color_space,color_primaries,color_transfer', false);
            expected = ["width=32", "height=18", "r_frame_rate=30000/1001", ...
                "color_range=pc", "color_space=bt709", "color_primaries=bt709", ...
                "color_transfer=bt709"];
            for entry = expected
                testCase.verifySubstring(metadata, entry);
            end

            % Read the native Y plane. A grayscale conversion can expand
            % limited-range white to 255 and hide a conversion error.
            rawOutput = fullfile(testCase.TestRoot, "decoded.y");
            command = sprintf(['ffmpeg -v error -i %s -vf extractplanes=y ' ...
                '-frames:v 1 -f rawvideo %s'], ...
                TestFFmpegVideoWriter.shellQuote(output), ...
                TestFFmpegVideoWriter.shellQuote(rawOutput));
            [status, message] = TestFFmpegVideoWriter.runFFmpegCommand(command);
            testCase.assertEqual(status, 0, message);
            file = fopen(rawOutput, 'rb');
            cleanup = onCleanup(@() fclose(file));
            y = fread(file, [32 18], '*uint8').';
            testCase.verifyEqual(y(8, 8), uint8(255));
            testCase.verifyEqual(double(y(8, 24)), 54, 'AbsTol', 2);
            testCase.verifyEqual(double(y(18, 24)), 255, 'AbsTol', 2);
        end

        function missingOutputFolderFailsAtOpen(testCase)
            writer = FFmpegVideoWriter(fullfile(testCase.TestRoot, "missing", "video.mp4"));
            testCase.verifyError(@() open(writer), 'FFmpegVideoWriter:OutputFolderMissing');
            testCase.verifyFalse(writer.IsOpen);
        end

        function savedWriterLoadsClosed(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "saved.mp4");
            config = fullfile(testCase.TestRoot, "writer.mat");
            writer = TestFFmpegVideoWriter.newFastWriter(output);
            writer.FrameRate = "30000/1001";
            writer.Overwrite = 1;
            open(writer);
            writeVideo(writer, zeros(4, 4, 3, 'uint8'));
            save(config, 'writer');
            loaded = load(config, 'writer');
            testCase.verifyFalse(loaded.writer.IsOpen);
            testCase.verifyFalse(loaded.writer.IsEncoding);
            testCase.verifyEmpty(loaded.writer.Width);
            testCase.verifyEqual(loaded.writer.FramesWritten, 0);
            testCase.verifyEqual(loaded.writer.FrameRate, "30000/1001");
            testCase.verifyTrue(loaded.writer.Overwrite);
            testCase.verifyEqual(loaded.writer.FFmpegOptions, writer.FFmpegOptions);
            close(writer);
        end

        function lazyWriterKeepsOutputPathAfterChangingFolder(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            oldFolder = pwd;
            cleanup = onCleanup(@() cd(oldFolder));
            cd(testCase.TestRoot);
            writer = TestFFmpegVideoWriter.newFastWriter("-version.mp4");
            open(writer);
            cd(oldFolder);
            writeVideo(writer, zeros(4, 6, 3, 'uint8'));
            close(writer);
            testCase.verifyGreaterThan(dir(fullfile(testCase.TestRoot, "-version.mp4")).bytes, 0);
        end

        function acceptsGetframeStruct(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "struct.mp4");
            writer = TestFFmpegVideoWriter.newFastWriter(output);
            open(writer);
            frame = struct('cdata', uint8(ones(6, 8, 3) * 127), 'colormap', []);
            writeVideo(writer, frame);
            close(writer);
            testCase.verifyEqual(writer.FramesWritten, 1);
            testCase.verifyTrue(isfile(output));
        end

        function rejectsNonUint8Input(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "bad_input.mp4");
            writer = TestFFmpegVideoWriter.newFastWriter(output);
            open(writer);
            testCase.verifyError(@() writeVideo(writer, zeros(4, 4, 3)), ...
                'FFmpegVideoWriter:InvalidFrame');
            close(writer);
        end

        function overwriteBehavior(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "existing.mp4");
            file = fopen(output, 'w');
            fwrite(file, uint8(1));
            fclose(file);

            writer = TestFFmpegVideoWriter.newFastWriter(output);
            testCase.verifyError(@() open(writer), 'FFmpegVideoWriter:OutputExists');

            writer.Overwrite = true;
            open(writer);
            writeVideo(writer, zeros(4, 4, 3, 'uint8'));
            close(writer);
            testCase.verifyGreaterThan(dir(output).bytes, 1);
        end

        function lazyWritersCannotClaimSameDestination(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "shared.mp4");
            first = TestFFmpegVideoWriter.newFastWriter(output);
            second = TestFFmpegVideoWriter.newFastWriter(output);
            open(first);
            open(second);
            rgb = zeros(4, 4, 3, 'uint8');
            writeVideo(first, rgb);
            testCase.verifyError(@() writeVideo(second, rgb), ...
                'FFmpegVideoWriter:OutputExists');
            testCase.verifyFalse(second.IsOpen);
            close(first);
            testCase.verifyGreaterThan(dir(output).bytes, 0);
        end

        function pathContainingSpaces(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "video path with spaces.mp4");
            writer = TestFFmpegVideoWriter.newFastWriter(output);
            open(writer);
            writeVideo(writer, zeros(4, 6, 3, 'uint8'));
            close(writer);
            testCase.verifyTrue(isfile(output));
        end

        function customExecutablePath(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            executable = TestFFmpegVideoWriter.findExecutable('ffmpeg');
            testCase.assumeNotEmpty(executable);
            output = fullfile(testCase.TestRoot, "custom_path.mp4");
            writer = TestFFmpegVideoWriter.newFastWriter(output);
            writer.FFmpegPath = executable;
            open(writer);
            writeVideo(writer, zeros(4, 6, 3, 'uint8'));
            close(writer);
            testCase.verifyTrue(isfile(output));
        end

        function customArgumentsAreHonored(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            testCase.assumeTrue(testCase.FFprobeAvailable);
            output = fullfile(testCase.TestRoot, "lossless.mkv");
            writer = FFmpegVideoWriter(output, "Overwrite", true, ...
                "FFmpegOptions", ["-c:v", "ffv1", "-pix_fmt", "rgb24"]);
            open(writer);
            writeVideo(writer, zeros(4, 6, 3, 'uint8'));
            close(writer);
            metadata = TestFFmpegVideoWriter.probe(output, ...
                'stream=codec_name,pix_fmt', false);
            testCase.verifySubstring(metadata, "codec_name=ffv1");
        end

        function ffmpegFailureIncludesDiagnostic(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "failure.mp4");
            writer = FFmpegVideoWriter(output, "Overwrite", true, ...
                "FFmpegOptions", ["-definitely-not-a-real-ffmpeg-option", "x"]);
            open(writer);
            caught = [];
            try
                writeVideo(writer, zeros(4, 4, 3, 'uint8'));
                close(writer);
            catch exception
                caught = exception;
            end
            testCase.verifyNotEmpty(caught);
            validIdentifiers = ["FFmpegVideoWriter:WriteFailed", ...
                "FFmpegVideoWriter:FFmpegFailed"];
            testCase.verifyTrue(any(string(caught.identifier) == validIdentifiers));
            testCase.verifySubstring(string(caught.message), "FFmpeg");
            close(writer); % safe after the failure path
            testCase.verifyFalse(isfile(output));

            marker = fopen(output, 'w');
            fwrite(marker, uint8(1));
            fclose(marker);
            open(writer);
            writeVideo(writer, zeros(4, 4, 3, 'uint8'));
            testCase.verifyError(@() close(writer), 'FFmpegVideoWriter:FFmpegFailed');
            testCase.verifyEqual(dir(output).bytes, 1);
        end

        function missingExecutableIsReported(testCase)
            writer = FFmpegVideoWriter(fullfile(testCase.TestRoot, "never.mp4"), ...
                "FFmpegPath", fullfile(testCase.TestRoot, "missing ffmpeg"));
            testCase.verifyFalse(FFmpegVideoWriter.isFFmpegAvailable(writer.FFmpegPath));
            testCase.verifyError(@() open(writer), ...
                'FFmpegVideoWriter:FFmpegUnavailable');
        end

        function byteOrderingRoundTrip(testCase)
            testCase.assumeTrue(testCase.FFmpegAvailable);
            output = fullfile(testCase.TestRoot, "ordering.mkv");
            rawOutput = fullfile(testCase.TestRoot, "decoded.rgb");
            writer = FFmpegVideoWriter(output, "Overwrite", true, ...
                "FFmpegOptions", ["-c:v", "ffv1", "-pix_fmt", "rgb24"]);

            rgb = zeros(2, 4, 3, 'uint8');
            rgb(1, 1, :) = uint8([255 0 0]);
            rgb(1, 2, :) = uint8([0 255 0]);
            rgb(1, 3, :) = uint8([0 0 255]);
            rgb(1, 4, :) = uint8([255 255 255]);
            rgb(2, 1, :) = uint8([1 2 3]);
            rgb(2, 2, :) = uint8([17 33 65]);
            rgb(2, 3, :) = uint8([128 129 130]);
            rgb(2, 4, :) = uint8([250 200 150]);

            open(writer);
            writeVideo(writer, rgb);
            close(writer);

            command = sprintf('ffmpeg -hide_banner -loglevel error -y -i %s -frames:v 1 -f rawvideo -pix_fmt rgb24 %s', ...
                TestFFmpegVideoWriter.shellQuote(output), ...
                TestFFmpegVideoWriter.shellQuote(rawOutput));
            [status, message] = TestFFmpegVideoWriter.runFFmpegCommand(command);
            testCase.assertEqual(status, 0, message);
            file = fopen(rawOutput, 'rb');
            cleanup = onCleanup(@() fclose(file));
            decoded = fread(file, inf, '*uint8');
            expected = permute(rgb, [3 2 1]);
            testCase.verifyEqual(decoded, expected(:));
            clear cleanup
        end
    end

    methods (Static, Access = private)
        function writer = newFastWriter(output)
            writer = FFmpegVideoWriter(output, "Overwrite", false, ...
                "FFmpegOptions", ["-c:v", "libx264", "-preset", ...
                "ultrafast", "-crf", "18", "-pix_fmt", "yuv420p"]);
        end

        function setFrameRate(writer, value)
            writer.FrameRate = value;
        end

        function metadata = probe(filename, entries, countFrames)
            if countFrames
                countArgument = '-count_frames ';
            else
                countArgument = '';
            end
            command = sprintf(['ffprobe -v error %s-select_streams v:0 ' ...
                '-show_entries %s -of default=noprint_wrappers=1 %s'], ...
                countArgument, entries, TestFFmpegVideoWriter.shellQuote(filename));
            [status, output] = TestFFmpegVideoWriter.runFFmpegCommand(command);
            if status ~= 0
                error('TestFFmpegVideoWriter:ProbeFailed', '%s', output);
            end
            metadata = string(output);
        end

        function [status, output] = runFFmpegCommand(command)
            if isunix && ~ismac
                % Use system libraries for FFmpeg, as the writer does.
                command = ['env -u LD_LIBRARY_PATH ' command];
            end
            [status, output] = system(command);
        end

        function executable = findExecutable(name)
            if ispc
                command = "where " + name;
            else
                command = "command -v " + name;
            end
            [status, output] = system(command);
            if status == 0
                lines = splitlines(strtrim(string(output)));
                executable = lines(1);
            else
                executable = "";
            end
        end

        function quoted = shellQuote(value)
            value = string(value);
            doubleQuote = string(char(34));
            escapedQuote = string([char(92), char(34)]);
            quoted = doubleQuote + replace(value, doubleQuote, escapedQuote) + doubleQuote;
            quoted = char(quoted);
        end

        function removeTree(folder)
            if isfolder(folder)
                rmdir(folder, 's');
            end
        end
    end
end
