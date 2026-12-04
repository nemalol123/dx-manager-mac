package com.genymobile.scrcpy.audio;

import com.genymobile.scrcpy.AndroidVersions;
import com.genymobile.scrcpy.AsyncProcessor;
import com.genymobile.scrcpy.device.Streamer;
import com.genymobile.scrcpy.util.IO;
import com.genymobile.scrcpy.util.Ln;

import android.media.MediaCodec;
import android.os.Build;

import java.io.IOException;
import java.nio.ByteBuffer;

public final class AudioRawRecorder implements AsyncProcessor {

    private final AudioCapture capture;
    private final Streamer streamer;

    private Thread thread;

    /**
     * DX Manager: after this much continuous digital silence, packets stop until sound comes back (the first non-silent buffer is sent at
     * once). Saves ~1.5 Mbit/s while nothing plays; the client treats the gap as idle.
     */
    private static final int SILENCE_MS = 200;
    private static final long SILENCE_BYTES = (long) AudioConfig.SAMPLE_RATE * AudioConfig.CHANNELS * AudioConfig.BYTES_PER_SAMPLE * SILENCE_MS / 1000;

    public AudioRawRecorder(AudioCapture capture, Streamer streamer) {
        this.capture = capture;
        this.streamer = streamer;
    }

    private void record() throws IOException, AudioCaptureException {
        if (Build.VERSION.SDK_INT < AndroidVersions.API_30_ANDROID_11) {
            Ln.w("Audio disabled: it is not supported before Android 11");
            streamer.writeDisableStream(false);
            return;
        }

        final ByteBuffer buffer = ByteBuffer.allocateDirect(AudioConfig.MAX_READ_SIZE);
        final MediaCodec.BufferInfo bufferInfo = new MediaCodec.BufferInfo();

        try {
            try {
                capture.start();
            } catch (Throwable t) {
                // Notify the client that the audio could not be captured
                streamer.writeDisableStream(false);
                throw t;
            }

            streamer.writeAudioHeader();
            long silentBytes = 0;
            while (!Thread.currentThread().isInterrupted()) {
                buffer.position(0);
                int r = capture.read(buffer, bufferInfo);
                if (r < 0) {
                    throw new IOException("Could not read audio: " + r);
                }
                buffer.limit(r);

                if (isSilent(buffer, r)) {
                    silentBytes += r;
                    if (silentBytes > SILENCE_BYTES) {
                        continue;
                    }
                } else {
                    silentBytes = 0;
                }

                streamer.writePacket(buffer, bufferInfo);
            }
        } catch (IOException e) {
            // Broken pipe is expected on close, because the socket is closed by the client
            if (!IO.isBrokenPipe(e)) {
                Ln.e("Audio capture error", e);
            }
        } finally {
            capture.stop();
        }
    }

    /** True if the first {@code size} bytes of the buffer are all zero (absolute reads: the position is unchanged). */
    private static boolean isSilent(ByteBuffer buffer, int size) {
        int i = 0;
        for (; i + 8 <= size; i += 8) {
            if (buffer.getLong(i) != 0) {
                return false;
            }
        }
        for (; i < size; ++i) {
            if (buffer.get(i) != 0) {
                return false;
            }
        }
        return true;
    }

    @Override
    public void start(TerminationListener listener) {
        thread = new Thread(() -> {
            boolean fatalError = false;
            try {
                record();
            } catch (AudioCaptureException e) {
                // Do not print stack trace, a user-friendly error-message has already been logged
            } catch (Throwable t) {
                Ln.e("Audio recording error", t);
                fatalError = true;
            } finally {
                Ln.d("Audio recorder stopped");
                listener.onTerminated(fatalError);
            }
        }, "audio-raw");
        thread.start();
    }

    @Override
    public void stop() {
        if (thread != null) {
            thread.interrupt();
        }
    }

    @Override
    public void join() throws InterruptedException {
        if (thread != null) {
            thread.join();
        }
    }
}
