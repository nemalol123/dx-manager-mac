package com.genymobile.scrcpy.audio;

import com.genymobile.scrcpy.AndroidVersions;
import com.genymobile.scrcpy.FakeContext;
import com.genymobile.scrcpy.util.Ln;

import android.annotation.SuppressLint;
import android.annotation.TargetApi;
import android.content.Context;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.MediaCodec;
import android.os.Binder;
import android.os.Build;
import android.os.IBinder;
import android.os.Parcel;
import android.os.RemoteException;

import java.lang.reflect.Method;
import java.nio.ByteBuffer;

public final class AudioPlaybackCapture implements AudioCapture {

    private final boolean keepPlayingOnDevice;
    // DX Manager: only the apps shown on the DeX display are captured, the others keep playing on the phone
    private final boolean followDex;
    private Object audioPolicy;
    private Object audioMix;
    private Thread routing;
    private static final int NOBODY_UID = 9999;

    private AudioRecord recorder;
    private AudioRecordReader reader;

    public AudioPlaybackCapture(boolean keepPlayingOnDevice) {
        this(keepPlayingOnDevice, false);
    }

    public AudioPlaybackCapture(boolean keepPlayingOnDevice, boolean followDex) {
        this.keepPlayingOnDevice = keepPlayingOnDevice;
        this.followDex = followDex;
    }

    private static Object buildRule(java.util.Set<Integer> uids) throws ReflectiveOperationException {
        Class<?> ruleClass = Class.forName("android.media.audiopolicy.AudioMixingRule");
        Class<?> builderClass = Class.forName("android.media.audiopolicy.AudioMixingRule$Builder");
        Object builder = builderClass.getConstructor().newInstance();
        builderClass.getMethod("setTargetMixRole", int.class).invoke(builder, ruleClass.getField("MIX_ROLE_PLAYERS").getInt(null));
        Method addMixRule = builderClass.getMethod("addMixRule", int.class, Object.class);
        int usage = ruleClass.getField("RULE_MATCH_ATTRIBUTE_USAGE").getInt(null);
        for (int u : USAGES) {
            addMixRule.invoke(builder, usage, new AudioAttributes.Builder().setUsage(u).build());
        }
        if (uids != null) {
            int matchUid = ruleClass.getField("RULE_MATCH_UID").getInt(null);
            if (uids.isEmpty()) {
                addMixRule.invoke(builder, matchUid, NOBODY_UID);
            }
            for (int uid : uids) {
                addMixRule.invoke(builder, matchUid, uid);
            }
        }
        builderClass.getMethod("voiceCommunicationCaptureAllowed", boolean.class).invoke(builder, true);
        return builderClass.getMethod("build").invoke(builder);
    }

    private static final int[] USAGES = {
            AudioAttributes.USAGE_ALARM, AudioAttributes.USAGE_ASSISTANCE_ACCESSIBILITY, AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE,
            AudioAttributes.USAGE_ASSISTANCE_SONIFICATION, AudioAttributes.USAGE_ASSISTANT, AudioAttributes.USAGE_GAME, AudioAttributes.USAGE_MEDIA,
            AudioAttributes.USAGE_NOTIFICATION, AudioAttributes.USAGE_NOTIFICATION_EVENT, AudioAttributes.USAGE_NOTIFICATION_RINGTONE,
            AudioAttributes.USAGE_UNKNOWN, AudioAttributes.USAGE_VOICE_COMMUNICATION, AudioAttributes.USAGE_VOICE_COMMUNICATION_SIGNALLING,
    };

    // DX Manager: the routing follows the tasks of the DeX display. A task stack listener triggers a refresh when they change (with a slow
    // safety poll); without it, they are polled.
    private static final long POLL_MS = 1500;
    private static final long SAFETY_POLL_MS = 5000;
    private static final long COALESCE_MS = 100;
    private final Object taskSignal = new Object();
    private boolean tasksChanged; // guarded by taskSignal
    private Object taskManager;
    private Object taskListener;

    private void onTasksChanged() {
        synchronized (taskSignal) {
            tasksChanged = true;
            taskSignal.notify();
        }
    }

    /** Register an ITaskStackListener (a plain Binder: every callback is a oneway "something changed"). Returns false if unavailable. */
    @SuppressLint("PrivateApi")
    private boolean registerTaskStackListener() {
        try {
            IBinder service = (IBinder) Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "activity_task");
            Object atm = Class.forName("android.app.IActivityTaskManager$Stub").getMethod("asInterface", IBinder.class).invoke(null, service);
            Class<?> listenerClass = Class.forName("android.app.ITaskStackListener");
            Binder binder = new Binder("android.app.ITaskStackListener") {
                @Override
                protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) throws RemoteException {
                    if (code >= FIRST_CALL_TRANSACTION && code <= LAST_CALL_TRANSACTION) {
                        onTasksChanged();
                        return true;
                    }
                    return super.onTransact(code, data, reply, flags);
                }
            };
            Object listener = Class.forName("android.app.ITaskStackListener$Stub").getMethod("asInterface", IBinder.class).invoke(null, binder);
            atm.getClass().getMethod("registerTaskStackListener", listenerClass).invoke(atm, listener);
            taskManager = atm;
            taskListener = listener;
            return true;
        } catch (Throwable t) {
            Ln.w("Task stack listener unavailable, polling the DeX tasks every " + POLL_MS + " ms: " + t);
            return false;
        }
    }

    private void unregisterTaskStackListener() {
        if (taskListener == null) {
            return;
        }
        try {
            taskManager.getClass().getMethod("unregisterTaskStackListener", Class.forName("android.app.ITaskStackListener"))
                    .invoke(taskManager, taskListener);
        } catch (Throwable t) {
            Ln.w("Could not unregister the task stack listener: " + t);
        }
        taskListener = null;
    }

    private void followDexDisplay() {
        routing = new Thread(() -> {
            java.util.Set<Integer> current = new java.util.HashSet<>();
            long period = registerTaskStackListener() ? SAFETY_POLL_MS : POLL_MS;
            synchronized (taskSignal) {
                tasksChanged = true; // first refresh right away
            }
            try {
                while (!Thread.currentThread().isInterrupted()) {
                    boolean signalled;
                    synchronized (taskSignal) {
                        if (!tasksChanged) {
                            taskSignal.wait(period);
                        }
                        signalled = tasksChanged;
                        tasksChanged = false;
                    }
                    if (signalled) {
                        // Task changes come in bursts: one refresh for the burst
                        Thread.sleep(COALESCE_MS);
                        synchronized (taskSignal) {
                            tasksChanged = false;
                        }
                    }
                    java.util.Set<Integer> uids = com.genymobile.scrcpy.video.DexDisplay.appUids();
                    if (uids == null || uids.equals(current)) {
                        continue;
                    }
                    Object rule = buildRule(uids);
                    java.util.List<android.util.Pair<Object, Object>> update = new java.util.ArrayList<>();
                    update.add(new android.util.Pair<>(audioMix, rule));
                    Method m = audioPolicy.getClass().getMethod("updateMixingRules", java.util.List.class);
                    int r = (int) m.invoke(audioPolicy, update);
                    if (r == 0) {
                        current = uids;
                        Ln.i("Sound of " + uids.size() + " DeX app(s) sent to the computer, the others play on the phone");
                    } else {
                        Ln.w("updateMixingRules() returned " + r);
                    }
                }
            } catch (InterruptedException e) {
                // stopped
            } catch (Throwable t) {
                Ln.e("Audio routing stopped", t);
            } finally {
                unregisterTaskStackListener();
            }
        }, "dxm-audio-routing");
        routing.setDaemon(true);
        routing.start();
    }

    @TargetApi(AndroidVersions.API_26_ANDROID_8_0)
    @SuppressLint("PrivateApi")
    private AudioRecord createAudioRecord() throws AudioCaptureException {
        // See <https://github.com/Genymobile/scrcpy/issues/4380>
        try {
            Class<?> audioMixingRuleClass = Class.forName("android.media.audiopolicy.AudioMixingRule");
            // Before the first update, nothing is captured with followDex: no app is on the DeX display yet
            Object audioMixingRule = buildRule(followDex ? new java.util.HashSet<>() : null);

            Class<?> audioMixClass = Class.forName("android.media.audiopolicy.AudioMix");
            Class<?> audioMixBuilderClass = Class.forName("android.media.audiopolicy.AudioMix$Builder");

            // AudioMix.Builder audioMixBuilder = new AudioMix.Builder(audioMixingRule);
            Object audioMixBuilder = audioMixBuilderClass.getConstructor(audioMixingRuleClass).newInstance(audioMixingRule);

            // audioMixBuilder.setFormat(createAudioFormat());
            Method setFormat = audioMixBuilder.getClass().getMethod("setFormat", AudioFormat.class);
            setFormat.invoke(audioMixBuilder, AudioConfig.createAudioFormat());

            String routeFlagName = keepPlayingOnDevice ? "ROUTE_FLAG_LOOP_BACK_RENDER" : "ROUTE_FLAG_LOOP_BACK";
            int routeFlags = audioMixClass.getField(routeFlagName).getInt(null);

            // audioMixBuilder.setRouteFlags(routeFlag);
            Method setRouteFlags = audioMixBuilder.getClass().getMethod("setRouteFlags", int.class);
            setRouteFlags.invoke(audioMixBuilder, routeFlags);

            // AudioMix audioMix = audioMixBuilder.build();
            Object audioMix = audioMixBuilderClass.getMethod("build").invoke(audioMixBuilder);

            Class<?> audioPolicyClass = Class.forName("android.media.audiopolicy.AudioPolicy");
            Class<?> audioPolicyBuilderClass = Class.forName("android.media.audiopolicy.AudioPolicy$Builder");

            // AudioPolicy.Builder audioPolicyBuilder = new AudioPolicy.Builder();
            Object audioPolicyBuilder = audioPolicyBuilderClass.getConstructor(Context.class).newInstance(FakeContext.get());

            // audioPolicyBuilder.addMix(audioMix);
            Method addMixMethod = audioPolicyBuilderClass.getMethod("addMix", audioMixClass);
            addMixMethod.invoke(audioPolicyBuilder, audioMix);

            // AudioPolicy audioPolicy = audioPolicyBuilder.build();
            Object audioPolicy = audioPolicyBuilderClass.getMethod("build").invoke(audioPolicyBuilder);
            this.audioPolicy = audioPolicy;
            this.audioMix = audioMix;

            // AudioManager.registerAudioPolicyStatic(audioPolicy);
            Method registerAudioPolicyStaticMethod = AudioManager.class.getDeclaredMethod("registerAudioPolicyStatic", audioPolicyClass);
            registerAudioPolicyStaticMethod.setAccessible(true);
            int result = (int) registerAudioPolicyStaticMethod.invoke(null, audioPolicy);
            if (result != 0) {
                throw new RuntimeException("registerAudioPolicy() returned " + result);
            }

            // audioPolicy.createAudioRecordSink(audioPolicy);
            Method createAudioRecordSinkClass = audioPolicyClass.getMethod("createAudioRecordSink", audioMixClass);
            return (AudioRecord) createAudioRecordSinkClass.invoke(audioPolicy, audioMix);
        } catch (Exception e) {
            Ln.e("Could not capture audio playback", e);
            throw new AudioCaptureException();
        }
    }

    @Override
    public void checkCompatibility() throws AudioCaptureException {
        if (Build.VERSION.SDK_INT < AndroidVersions.API_33_ANDROID_13) {
            Ln.w("Audio disabled: audio playback capture source not supported before Android 13");
            throw new AudioCaptureException();
        }
    }

    @Override
    public void start() throws AudioCaptureException {
        recorder = createAudioRecord();
        recorder.startRecording();
        reader = new AudioRecordReader(recorder);
        if (followDex) {
            followDexDisplay();
        }
    }

    @Override
    public void stop() {
        if (routing != null) {
            routing.interrupt();
        }
        if (recorder != null) {
            // Will call .stop() if necessary, without throwing an IllegalStateException
            recorder.release();
        }
    }

    @Override
    @TargetApi(AndroidVersions.API_24_ANDROID_7_0)
    public int read(ByteBuffer outDirectBuffer, MediaCodec.BufferInfo outBufferInfo) {
        return reader.read(outDirectBuffer, outBufferInfo);
    }
}
