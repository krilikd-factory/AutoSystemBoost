package org.asb.capturefixture;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import android.view.SurfaceView;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.VideoView;
import java.lang.reflect.Method;
import java.util.ArrayDeque;
import java.util.Locale;

/**
 * Manual A/B fixture. It never collects, stores or exports screenshots, media or identifiers.
 * What it records is shown on screen only: for every screenshot Android reports
 * (Activity.ScreenCaptureCallback, API 34+) the frame number the synthetic clock layer was
 * showing and the local video position, and the frame shown when the app left the foreground
 * (the reference for the Recents thumbnail). The tester compares those numbers with the image.
 */
public class MainActivity extends Activity {
    private TextView state;
    private TextView log;
    private VideoView video;
    private FrameClockView clock;
    private boolean secureWindow;
    private boolean secureLayer;
    private boolean skipLayer;
    private boolean videoChosen;
    private int captures;
    private final ArrayDeque<String> entries = new ArrayDeque<>();
    private final Activity.ScreenCaptureCallback onCapture = this::recordCapture;

    private void button(LinearLayout layout, String label, Runnable action) {
        Button b = new Button(this); b.setText(label); b.setOnClickListener(v -> action.run()); layout.addView(b);
    }

    @Override public void onCreate(Bundle saved) {
        super.onCreate(saved);
        final boolean secureSurface = getIntent().getBooleanExtra("secure_surface", false);
        LinearLayout root = new LinearLayout(this); root.setOrientation(LinearLayout.VERTICAL);
        state = new TextView(this); state.setText("Negative control: normal window and layers"); root.addView(state);
        clock = new FrameClockView(this);
        // SurfaceView.setSecure must be set before attachment; the recreate buttons below
        // restart the activity rather than claim that a late call applies.
        clock.setSecure(secureSurface);
        root.addView(clock, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 360));
        video = new VideoView(this);
        video.setSecure(secureSurface);
        root.addView(video, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 360));
        log = new TextView(this); root.addView(log);
        button(root, "Clock: play", () -> { clock.play(); status(); });
        button(root, "Clock: pause", () -> { clock.pause(); status(); });
        button(root, "Choose local unprotected video", () -> {
            Intent i = new Intent(Intent.ACTION_OPEN_DOCUMENT); i.setType("video/*");
            i.addCategory(Intent.CATEGORY_OPENABLE); startActivityForResult(i, 1);
        });
        button(root, "Video: play", () -> { if (videoChosen) video.start(); status(); });
        button(root, "Video: pause", () -> { if (videoChosen) video.pause(); status(); });
        button(root, "Toggle FLAG_SECURE (restricted control)", () -> {
            secureWindow = !secureWindow;
            if (secureWindow) getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
            else getWindow().clearFlags(WindowManager.LayoutParams.FLAG_SECURE);
            status();
        });
        button(root, "Recreate with secure SurfaceViews (restricted control)", () -> recreateWith(true));
        button(root, "Recreate with ordinary SurfaceViews", () -> recreateWith(false));
        button(root, "Reassert SurfaceControl secure", () -> { secureLayer = !secureLayer; layerFlag("setSecure", secureLayer); });
        button(root, "Reassert SurfaceControl skip screenshot", () -> { skipLayer = !skipLayer; layerFlag("setSkipScreenshot", skipLayer); });
        button(root, "Open secondary player process", () -> startActivity(new Intent(this, PlayerActivity.class)));
        ScrollView scroll = new ScrollView(this); scroll.addView(root); setContentView(scroll);
        status();
    }

    private void recreateWith(boolean secure) {
        Intent i = new Intent(this, getClass()); i.putExtra("secure_surface", secure); startActivity(i); finish();
    }

    private String snapshot() {
        final String clockState = clock.playing() ? "playing" : clock.frame() == 0 ? "static" : "paused";
        final String videoState = !videoChosen ? "none" : video.isPlaying() ? "playing" : "paused";
        return String.format(Locale.ROOT, "clock F%06d (%s), video %.2f s (%s), FLAG_SECURE=%b, secure surfaces=%b",
                clock.frame(), clockState, video.getCurrentPosition() / 1000.0, videoState, secureWindow,
                getIntent().getBooleanExtra("secure_surface", false));
    }

    private void status() { state.setText("Now: " + snapshot()); }

    private void add(String entry) {
        if (entries.size() == 8) entries.removeFirst();
        entries.addLast(entry);
        log.setText(String.join("\n", entries));
    }

    /** Called on the main thread right after the system reports a screenshot of this window. */
    private void recordCapture() { add(String.format(Locale.ROOT, "#%d screenshot: %s", ++captures, snapshot())); }

    @Override protected void onStart() {
        super.onStart();
        registerScreenCaptureCallback(getMainExecutor(), onCapture);
    }

    @Override protected void onStop() {
        unregisterScreenCaptureCallback(onCapture);
        super.onStop();
    }

    @Override protected void onPause() {
        // The Recents thumbnail is taken as the app leaves; this is the frame it should show.
        add("left foreground: " + snapshot());
        super.onPause();
    }

    private void layerFlag(String name, boolean value) {
        try {
            Object surface = video.getSurfaceControl();
            if (surface == null) throw new IllegalStateException("Surface unavailable; start video first");
            Class<?> sc = Class.forName("android.view.SurfaceControl");
            Class<?> tx = Class.forName("android.view.SurfaceControl$Transaction");
            Object transaction = tx.getConstructor().newInstance();
            Method setter = tx.getDeclaredMethod(name, sc, boolean.class); setter.setAccessible(true);
            setter.invoke(transaction, surface, value); tx.getMethod("apply").invoke(transaction);
            state.setText(name + " requested: " + value + " (capture result must be checked separately)");
        } catch (ReflectiveOperationException | RuntimeException e) {
            state.setText(name + " unavailable on this build: " + e.getClass().getSimpleName());
        }
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request == 1 && result == RESULT_OK && data != null) {
            Uri uri = data.getData();
            if (uri != null) { video.setVideoURI(uri); videoChosen = true; video.start(); status(); }
        }
    }
}
