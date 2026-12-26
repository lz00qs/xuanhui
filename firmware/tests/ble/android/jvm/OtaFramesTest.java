package org.xuanhui.bleprobe;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Arrays;

public final class OtaFramesTest {
    private static void check(boolean condition) {
        if (!condition) throw new AssertionError();
    }

    private static void roundTrip(int mtu, int limit, long offset) throws Exception {
        byte[] source = new byte[16 * 1024];
        for (int i = 0; i < source.length; ++i) source[i] = (byte)(i % 251);
        int[] position = {0};
        OtaFrames.send(mtu, offset, source, packet -> {
            int start = position[0];
            int size = Math.min(limit, source.length - start);
            check(packet.length == size + 4);
            long actual = Integer.toUnsignedLong(ByteBuffer.wrap(packet).order(ByteOrder.LITTLE_ENDIAN).getInt());
            check(actual == offset + start);
            check(Arrays.equals(packet, 4, packet.length, source, start, start + size));
            position[0] += size;
        });
        check(position[0] == source.length);
    }

    private static void reject(int mtu, long offset, int length) throws Exception {
        try {
            OtaFrames.send(mtu, offset, new byte[length], packet -> { throw new AssertionError(); });
            throw new AssertionError();
        } catch (IOException expected) {
            check(expected.getMessage().startsWith("ota_"));
        }
    }

    public static void main(String[] args) throws Exception {
        roundTrip(104, 97, 0);
        roundTrip(247, 240, 0x12345678L);
        roundTrip(517, 240, 0xffffc000L);
        reject(103, 0, 4);
        reject(247, 1, 0);
        reject(247, 0, 16385);
        reject(247, -1, 2);
        reject(247, 0xffff_ffffL, 2);
        int[] sent = {0};
        try {
            OtaFrames.send(247, 0, new byte[16384], packet -> {
                if (++sent[0] == 3) throw new IOException("ack_lost");
            });
            throw new AssertionError();
        } catch (IOException expected) {
            check(expected.getMessage().equals("ack_lost") && sent[0] == 3);
        }
    }
}
