package org.xuanhui.bleprobe;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;

/** Split one USB batch into acknowledged ATT payloads, preserving absolute offsets. */
final class OtaFrames {
    static final int MIN_MTU = 104;
    static final int BATCH = 16 * 1024;

    interface Writer {
        void sendAndConfirm(byte[] packet) throws IOException, InterruptedException;
    }

    static void send(int mtu, long offset, byte[] data, Writer writer) throws IOException, InterruptedException {
        if (mtu < MIN_MTU || mtu > 517) throw new IOException("ota_mtu_required");
        if (data.length == 0 || data.length > BATCH || offset < 0 || offset > (1L << 32) - data.length)
            throw new IOException("ota_bad_batch");
        int limit = Math.min(240, mtu - 7); // ATT write header (3) and absolute offset (4).
        for (int pos = 0; pos < data.length; pos += limit) {
            int size = Math.min(data.length - pos, limit);
            byte[] packet = ByteBuffer.allocate(4 + size).order(ByteOrder.LITTLE_ENDIAN)
                    .putInt((int) (offset + pos)).put(data, pos, size).array();
            writer.sendAndConfirm(packet);
        }
    }
}
