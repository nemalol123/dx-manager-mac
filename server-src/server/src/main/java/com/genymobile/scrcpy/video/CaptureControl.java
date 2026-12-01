package com.genymobile.scrcpy.video;

import com.genymobile.scrcpy.util.Ln;

import android.media.MediaCodec;
import android.os.Bundle;

public class CaptureControl {

    public static final int RESET_REASON_TERMINATED = 1;
    public static final int RESET_REASON_DISPLAY_PROPERTIES_CHANGED = 1 << 1;
    public static final int RESET_REASON_CLIENT_RESET = 1 << 2;
    public static final int RESET_REASON_CLIENT_RESIZED = 1 << 3;

    private int reset = 0;

    // Current instance of MediaCodec to "interrupt" on reset
    private MediaCodec runningMediaCodec;
    private int requestedBitRate;

    public synchronized boolean isResetRequested() {
        return reset != 0;
    }

    public synchronized int consumeReset() {
        int value = reset;
        reset = 0;
        return value;
    }

    public synchronized void reset(int reason) {
        assert reason != 0;
        reset |= reason;
        if (runningMediaCodec != null) {
            try {
                runningMediaCodec.signalEndOfInputStream();
            } catch (IllegalStateException e) {
                // ignore
            }
        }
    }

    /** DX Manager extension: change the target bit rate of the running encoder (0 if it was never changed). */
    public synchronized void setVideoBitRate(int bitRate) {
        if (bitRate <= 0) {
            return;
        }
        requestedBitRate = bitRate;
        setParameter(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, bitRate);
    }

    public synchronized int getRequestedBitRate() {
        return requestedBitRate;
    }

    /** DX Manager extension: request a key frame without restarting the encoder. */
    public synchronized void requestKeyFrame() {
        setParameter(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0);
    }

    private void setParameter(String key, int value) {
        if (runningMediaCodec != null) {
            try {
                Bundle params = new Bundle();
                params.putInt(key, value);
                runningMediaCodec.setParameters(params);
            } catch (IllegalStateException e) {
                Ln.w("Could not set encoder parameter " + key + ": " + e.getMessage());
            }
        }
    }

    public synchronized void setRunningMediaCodec(MediaCodec runningMediaCodec) {
        this.runningMediaCodec = runningMediaCodec;
    }
}
