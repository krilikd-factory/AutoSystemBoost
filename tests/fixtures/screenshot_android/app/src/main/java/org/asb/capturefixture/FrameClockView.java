package org.asb.capturefixture;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.view.Choreographer;
import android.view.SurfaceHolder;
import android.view.SurfaceView;

/**
 * Synthetic, unprotected "video": a SurfaceView layer whose every frame shows its own number,
 * as digits and as a 16-bit black/white bar code along the bottom edge. A capture therefore
 * names the frame it contains, so a stale TaskSnapshot or a different scene cannot pass as a
 * current frame. It is an ordinary BLAST layer: no secure or protected flag is set unless the
 * activity was recreated with the secure-surface option.
 */
public final class FrameClockView extends SurfaceView implements SurfaceHolder.Callback, Choreographer.FrameCallback {
    private final Paint text = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint bar = new Paint();
    private volatile int frame;
    private boolean playing;
    private boolean ready;

    public FrameClockView(Context context) {
        super(context);
        getHolder().addCallback(this);
        text.setColor(Color.WHITE);
        text.setTextAlign(Paint.Align.CENTER);
    }

    public int frame() { return frame; }
    public boolean playing() { return playing; }

    public void play() {
        if (playing) return;
        playing = true;
        Choreographer.getInstance().postFrameCallback(this);
    }

    public void pause() {
        playing = false;
        Choreographer.getInstance().removeFrameCallback(this);
    }

    @Override public void doFrame(long frameTimeNanos) {
        if (!playing) return;
        frame++;
        draw();
        Choreographer.getInstance().postFrameCallback(this);
    }

    private void draw() {
        if (!ready) return;
        Canvas c = getHolder().lockHardwareCanvas();
        if (c == null) return;
        try {
            final int f = frame, w = c.getWidth(), h = c.getHeight();
            c.drawColor(Color.HSVToColor(new float[] {(f * 7) % 360, 0.65f, 0.55f}));
            text.setTextSize(h * 0.42f);
            c.drawText(String.format(java.util.Locale.ROOT, "F%06d", f), w / 2f, h * 0.62f, text);
            final float cell = w / 16f, top = h * 0.82f;
            for (int i = 0; i < 16; i++) {
                bar.setColor(((f >> (15 - i)) & 1) != 0 ? Color.WHITE : Color.BLACK);
                c.drawRect(i * cell, top, (i + 1) * cell, h, bar);
            }
        } finally {
            getHolder().unlockCanvasAndPost(c);
        }
    }

    @Override public void surfaceCreated(SurfaceHolder holder) { ready = true; draw(); }
    @Override public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) { draw(); }
    @Override public void surfaceDestroyed(SurfaceHolder holder) { ready = false; pause(); }
}
